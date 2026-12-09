#if os(macOS)
import AppKit
import Darwin
import Foundation
import os
import Shared
import SwiftUI

extension Notification.Name {
    static let v2ShowChief = Notification.Name("taskBoardV2ShowChief")
}

enum V2ChiefNotificationKey {
    static let pageID = "pageID"
    static let title = "title"
}

struct V2ChiefContext: Equatable, Sendable {
    let pageID: String?
    let title: String

    var validPageID: String? {
        V2ChiefService.validatePageID(pageID)
    }
}

// MARK: - Assignment Parser ("Assigned to: <agent> via <engine>")

enum V2Assignment {
    private static let directRegex = #/(?im)^\s*Assigned to:\s*(.+?)\s+via\s+(.+?)\s*$/#

    static func parse(_ text: String) -> (agent: String, engine: String)? {
        guard !text.isEmpty else { return nil }
        if let match = text.firstMatch(of: directRegex) {
            let agent = cleanSegment(String(match.1))
            let engine = cleanSegment(String(match.2))
            if !agent.isEmpty && !engine.isEmpty {
                return (agent: agent, engine: engine)
            }
        }
        // Fallback if markdown bold wrapped the prefix (e.g. **Assigned to:** Agent via Engine)
        if text.contains("**") {
            let unbolded = text.replacingOccurrences(of: "**", with: "")
            if let match = unbolded.firstMatch(of: directRegex) {
                let agent = cleanSegment(String(match.1))
                let engine = cleanSegment(String(match.2))
                if !agent.isEmpty && !engine.isEmpty {
                    return (agent: agent, engine: engine)
                }
            }
        }
        return nil
    }

    static func parse(item: TodoItem, rawProposedAction: String? = nil) -> (agent: String, engine: String)? {
        if let raw = rawProposedAction, let found = parse(raw) {
            return found
        }
        if let proposed = item.proposedAction, let found = parse(proposed) {
            return found
        }
        if let notes = item.notes, let found = parse(notes) {
            return found
        }
        return nil
    }

    static func isAssignmentLine(_ line: String) -> Bool {
        let stripped = line
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:[-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        return parse(stripped) != nil
    }

    static func strippingAssignmentLines(from text: String) -> String {
        guard !text.isEmpty else { return text }
        let lines = text.components(separatedBy: .newlines)
        let kept = lines.filter { !isAssignmentLine($0) }
        return kept.joined(separator: "\n")
    }

    private static func cleanSegment(_ raw: String) -> String {
        raw.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Chief JSON Models (Tolerant Decoding)

struct V2ChiefAgentInfo: Decodable, Equatable, Sendable {
    let name: String?
    let id: String?

    enum CodingKeys: String, CodingKey {
        case name
        case id
    }

    init(name: String? = nil, id: String? = nil) {
        self.name = name
        self.id = id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
        self.id = try? container.decodeIfPresent(String.self, forKey: .id)
    }
}

struct V2ChiefDecision: Decodable, Equatable, Sendable {
    let assignedLabel: String?
    let agent: V2ChiefAgentInfo?
    let engine: String?
    let reasons: [String]

    enum CodingKeys: String, CodingKey {
        case assignedLabel = "assigned_label"
        case agent
        case engine
        case reasons
    }

    init(
        assignedLabel: String? = nil,
        agent: V2ChiefAgentInfo? = nil,
        engine: String? = nil,
        reasons: [String] = []
    ) {
        self.assignedLabel = assignedLabel
        self.agent = agent
        self.engine = engine
        self.reasons = reasons
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.assignedLabel = try? container.decodeIfPresent(String.self, forKey: .assignedLabel)
        self.agent = try? container.decodeIfPresent(V2ChiefAgentInfo.self, forKey: .agent)
        self.engine = try? container.decodeIfPresent(String.self, forKey: .engine)
        let rawReasons = (try? container.decodeIfPresent([String].self, forKey: .reasons)) ?? []
        self.reasons = rawReasons
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var displayAssignedLabel: String? {
        if let label = assignedLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        let agentName = agent?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let engineName = engine?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !agentName.isEmpty && !engineName.isEmpty {
            return "\(agentName) via \(engineName)"
        }
        if !agentName.isEmpty { return agentName }
        if !engineName.isEmpty { return engineName }
        return nil
    }
}

struct V2ChiefAskResponse: Decodable, Equatable, Sendable {
    let ok: Bool
    let runID: String?
    let pageID: String?
    let url: String?
    let reply: String?
    let decision: V2ChiefDecision?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case runID = "run_id"
        case pageID = "page_id"
        case url
        case reply
        case decision
        case error
    }

    init(
        ok: Bool,
        runID: String? = nil,
        pageID: String? = nil,
        url: String? = nil,
        reply: String? = nil,
        decision: V2ChiefDecision? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.runID = runID
        self.pageID = pageID
        self.url = url
        self.reply = reply
        self.decision = decision
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = (try? container.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
        self.runID = try? container.decodeIfPresent(String.self, forKey: .runID)
        self.pageID = try? container.decodeIfPresent(String.self, forKey: .pageID)
        self.url = try? container.decodeIfPresent(String.self, forKey: .url)
        self.reply = try? container.decodeIfPresent(String.self, forKey: .reply)
        self.decision = try? container.decodeIfPresent(V2ChiefDecision.self, forKey: .decision)
        self.error = try? container.decodeIfPresent(String.self, forKey: .error)
    }
}

struct V2ChiefChatMessage: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let ts: String?
    let role: String
    let text: String
    let runID: String?
    let pageID: String?

    enum CodingKeys: String, CodingKey {
        case ts
        case role
        case text
        case runID = "run_id"
        case pageID = "page_id"
    }

    init(
        id: String,
        ts: String? = nil,
        role: String,
        text: String,
        runID: String? = nil,
        pageID: String? = nil
    ) {
        self.id = id
        self.ts = ts
        self.role = role
        self.text = text
        self.runID = runID
        self.pageID = pageID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let tsString = try? container.decodeIfPresent(String.self, forKey: .ts) {
            self.ts = tsString
        } else if let tsNumber = try? container.decodeIfPresent(Double.self, forKey: .ts) {
            self.ts = String(tsNumber)
        } else {
            self.ts = nil
        }
        self.role = ((try? container.decodeIfPresent(String.self, forKey: .role)) ?? "chief")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? ""
        self.runID = try? container.decodeIfPresent(String.self, forKey: .runID)
        self.pageID = try? container.decodeIfPresent(String.self, forKey: .pageID)
        let seed = [self.ts ?? "", self.role, self.runID ?? "", String(self.text.prefix(40))].joined(separator: "|")
        self.id = seed.isEmpty ? UUID().uuidString : seed
    }

    var isUser: Bool {
        role == "alex" || role == "user"
    }

    func withUniqueID(_ uniqueID: String) -> V2ChiefChatMessage {
        V2ChiefChatMessage(
            id: uniqueID,
            ts: ts,
            role: role,
            text: text,
            runID: runID,
            pageID: pageID
        )
    }
}

// MARK: - Formatting Helpers

enum V2ChiefFormatting {
    private static let localTimeZone: TimeZone = .current

    static func parseTimestamp(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        if let parsed = Formatting.TimestampParser().parse(trimmed) {
            return parsed
        }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFrac.date(from: trimmed) {
            return date
        }

        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        if let date = isoBasic.date(from: trimmed) {
            return date
        }

        let fallbackFormats = [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in fallbackFormats {
            formatter.dateFormat = fmt
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }

        if let seconds = Double(trimmed), seconds > 946_684_800 {
            let normalized = seconds > 10_000_000_000 ? (seconds / 1000.0) : seconds
            return Date(timeIntervalSince1970: normalized)
        }

        return nil
    }

    static func localTime(from raw: String?, timeZone: TimeZone = localTimeZone) -> String? {
        guard let date = parseTimestamp(raw) else { return nil }
        return localTime(from: date, timeZone: timeZone)
    }

    static func localTime(from date: Date, timeZone: TimeZone = localTimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return "\(formatter.string(from: date))"
    }
}

// MARK: - Chief CLI Runner Actor

enum V2ChiefError: LocalizedError, Sendable {
    case emptyRequest
    case invalidPageID
    case timedOut
    case processFailed(String)
    case invalidJSON
    case remoteError(String)

    var errorDescription: String? {
        switch self {
        case .emptyRequest:
            return "Type what you need from Chief of Staff."
        case .invalidPageID:
            return "Couldn’t link that task."
        case .timedOut:
            return "Chief of Staff took too long to reply. Please try again."
        case let .processFailed(detail):
            let trimmed = V2PlainText.humanize(detail)
            return trimmed.isEmpty ? "Couldn’t reach Chief of Staff right now." : trimmed
        case .invalidJSON:
            return "Got an unexpected reply from Chief of Staff. Please try again."
        case let .remoteError(message):
            let trimmed = V2PlainText.humanize(message)
            return trimmed.isEmpty ? "Chief of Staff ran into a problem." : trimmed
        }
    }
}

actor V2ChiefService {
    static let shared = V2ChiefService()

    private static let pageIDRegex = #/^[0-9a-fA-F-]{32,36}$/#
    private static let defaultTimeoutSeconds: TimeInterval = 120

    private struct ProcessOutput: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
        let timedOut: Bool
        let launchError: String?
    }

    nonisolated static var localBinaryURL: URL {
        if let path = BrainConfig.resolveLocalBin("taskboard-chief") {
            return URL(fileURLWithPath: path)
        }
        return BrainConfig.current.brainHome.appendingPathComponent("bin/taskboard-chief")
    }

    nonisolated static func localBinaryExists() -> Bool {
        BrainConfig.resolveLocalBin("taskboard-chief") != nil
    }

    nonisolated static func isLocalBrainHost(_ hostName: String = ProcessInfo.processInfo.hostName) -> Bool {
        BrainTransport.isLocalPrimaryBrainHost()
    }

    nonisolated static func validatePageID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.wholeMatch(of: pageIDRegex) != nil else {
            return nil
        }
        return trimmed
    }

    func ask(text: String, pageID: String? = nil, isTest: Bool = false) async throws -> V2ChiefAskResponse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw V2ChiefError.emptyRequest }

        var args = ["ask", "--text-stdin", "--json"]
        if let rawPageID = pageID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPageID.isEmpty {
            guard let valid = Self.validatePageID(rawPageID) else {
                throw V2ChiefError.invalidPageID
            }
            args.append(contentsOf: ["--page-id", valid])
        }
        if isTest {
            args.append("--test")
        }

        let response: V2ChiefAskResponse = try await executeAndDecode(
            args: args,
            stdinText: trimmed,
            as: V2ChiefAskResponse.self
        )
        if !response.ok, let err = response.error, !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw V2ChiefError.remoteError(err)
        }
        return response
    }

    func chat(limit: Int = 60) async throws -> [V2ChiefChatMessage] {
        let clamped = max(1, min(limit, 500))
        let args = ["chat", "--json", "--limit", String(clamped)]
        let decoded: [V2ChiefChatMessage] = try await executeAndDecode(
            args: args,
            stdinText: nil,
            as: [V2ChiefChatMessage].self
        )
        return decoded.enumerated().map { idx, item in
            item.withUniqueID("\(idx)-\(item.id)")
        }
    }

    func route(text: String) async throws -> V2ChiefAskResponse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw V2ChiefError.emptyRequest }
        let args = ["route", "--text-stdin", "--json"]
        return try await executeAndDecode(
            args: args,
            stdinText: trimmed,
            as: V2ChiefAskResponse.self
        )
    }

    // MARK: - Runner (Local vs SSH with Fallback)

    private func executeAndDecode<T: Decodable & Sendable>(
        args: [String],
        stdinText: String?,
        as type: T.Type
    ) async throws -> T {
        let stdinData = stdinText.map { Data($0.utf8) }
        let runLocalFirst = Self.isLocalBrainHost()

        let primary = await runCommand(local: runLocalFirst, args: args, stdinData: stdinData)

        if let decoded = Self.decodeTolerant(T.self, from: primary.stdout) {
            return decoded
        }

        // If SSH failed and local ~/.taskboard/bin/brain-chief exists, fall back locally.
        if !runLocalFirst && !primary.timedOut && Self.localBinaryExists() {
            let fallback = await runCommand(local: true, args: args, stdinData: stdinData)
            if let decoded = Self.decodeTolerant(T.self, from: fallback.stdout) {
                return decoded
            }
            if fallback.timedOut {
                throw V2ChiefError.timedOut
            }
            throw Self.makeFailureError(from: fallback)
        }

        if primary.timedOut {
            throw V2ChiefError.timedOut
        }
        if primary.exitCode == 0 {
            throw V2ChiefError.invalidJSON
        }
        throw Self.makeFailureError(from: primary)
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func runCommand(local: Bool, args: [String], stdinData: Data?) async -> ProcessOutput {
        let timeout = Self.defaultTimeoutSeconds
        return await Task.detached(priority: .userInitiated) {
            let res = BrainTransport.runBrainBin(
                "taskboard-chief",
                args: args,
                stdinData: stdinData,
                timeoutSeconds: timeout
            )
            return ProcessOutput(
                exitCode: res.exitCode,
                stdout: res.stdout,
                stderr: res.stderr,
                timedOut: res.timedOut,
                launchError: res.launchError
            )
        }.value
    }

    private static func runSubprocess(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        timeout: TimeInterval
    ) async -> ProcessOutput {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                let stdinPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                } else {
                    process.standardInput = FileHandle.nullDevice
                    stdinPipe = nil
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: ProcessOutput(
                        exitCode: -1,
                        stdout: Data(),
                        stderr: Data(),
                        timedOut: false,
                        launchError: error.localizedDescription
                    ))
                    return
                }

                let timeoutFlag = OSAllocatedUnfairLock(initialState: false)
                let pid = process.processIdentifier
                let timeoutWorkItem = DispatchWorkItem {
                    timeoutFlag.withLock { $0 = true }
                    if process.isRunning {
                        process.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                            if process.isRunning {
                                _ = Darwin.kill(pid, SIGKILL)
                            }
                        }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + timeout,
                    execute: timeoutWorkItem
                )

                // Drain stdout and stderr concurrently to avoid pipe buffer deadlocks.
                let readGroup = DispatchGroup()
                let collectedOut = OSAllocatedUnfairLock(initialState: Data())
                let collectedErr = OSAllocatedUnfairLock(initialState: Data())

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    collectedOut.withLock { $0 = data }
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    collectedErr.withLock { $0 = data }
                    readGroup.leave()
                }

                if let stdinPipe, let stdinData {
                    let writer = stdinPipe.fileHandleForWriting
                    do {
                        try writer.write(contentsOf: stdinData)
                    } catch {
                        // Process may have exited early; stderr/exit status will report it.
                    }
                    try? writer.close()
                }

                process.waitUntilExit()
                timeoutWorkItem.cancel()
                readGroup.wait()

                let timedOut = timeoutFlag.withLock { $0 }
                let outData = collectedOut.withLock { $0 }
                let errData = collectedErr.withLock { $0 }

                continuation.resume(returning: ProcessOutput(
                    exitCode: process.terminationStatus,
                    stdout: outData,
                    stderr: errData,
                    timedOut: timedOut,
                    launchError: nil
                ))
            }
        }
    }

    nonisolated static func decodeTolerant<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        guard !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode(T.self, from: data) {
            return direct
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Handle optional non-JSON banner lines before the JSON object/array.
        let openers: [(Character, Character)] = [("{", "}"), ("[", "]")]
        for (openChar, closeChar) in openers {
            if let start = trimmed.firstIndex(of: openChar),
               let end = trimmed.lastIndex(of: closeChar),
               start < end {
                let slice = String(trimmed[start...end])
                if let sliceData = slice.data(using: .utf8),
                   let decoded = try? decoder.decode(T.self, from: sliceData) {
                    return decoded
                }
            }
        }
        return nil
    }

    private static func makeFailureError(from output: ProcessOutput) -> V2ChiefError {
        if let launchError = output.launchError, !launchError.isEmpty {
            return .processFailed(launchError)
        }
        if let errResp = decodeTolerant(V2ChiefAskResponse.self, from: output.stdout),
           let errMsg = errResp.error, !errMsg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .remoteError(errMsg)
        }
        let stderrText = String(data: output.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stderrText.isEmpty {
            let firstLines = stderrText.components(separatedBy: .newlines).prefix(3).joined(separator: " ")
            return .processFailed(firstLines)
        }
        return .processFailed("Couldn’t reach Chief of Staff right now. Please try again.")
    }
}

// MARK: - Chief of Staff Sheet UI

@MainActor
struct V2ChiefPanelView: View {
    let model: V2Model
    let initialContext: V2ChiefContext?
    let onOpenCard: (_ pageID: String?, _ url: String?) -> Void
    let onClose: () -> Void

    @State private var activeContext: V2ChiefContext?
    @State private var messages: [V2LocalChatMessage] = []
    @State private var loadingTranscript = false
    @State private var promptText = ""
    @State private var composerFocused = false
    @State private var composerFocusNonce = 0
    @State private var composerHeight: CGFloat = 36
    @State private var selectedModel: V2GeminiChatModel = .fast
    @State private var inFlightScopes: Set<String> = []
    @State private var runningLabel = "Chief of Staff is thinking…"

    private var currentScopeKey: String {
        currentScopePageID ?? "__board__"
    }

    private var isRunning: Bool {
        inFlightScopes.contains(currentScopeKey)
    }
    @State private var copiedMessageID: String?
    @State private var copiedDraftID: String?
    @State private var lastResult: V2ChiefAskResponse?
    @State private var errorMessage: String?
    @State private var taggedAgent: V2AgentPickerOption?
    @State private var taggedClient: String?
    @State private var showAgentPicker = false
    @State private var showContextPicker = false

    init(
        model: V2Model,
        context: V2ChiefContext?,
        onOpenCard: @escaping (_ pageID: String?, _ url: String?) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.initialContext = context
        self.onOpenCard = onOpenCard
        self.onClose = onClose
        self._activeContext = State(initialValue: context)
    }

    private var canSubmit: Bool {
        !isRunning && !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var currentScopePageID: String? {
        activeContext?.validPageID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            transcriptSection
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let lastResult {
                Rectangle().fill(V2Theme.border).frame(height: 1)
                resultRow(lastResult)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(V2Theme.surface)
            }

            if let errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.dangerRed)
                        .padding(.top, 1)
                    Text(V2PlainText.humanize(errorMessage))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(V2Theme.surface)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            composerSection
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(V2Theme.sidebarBackground)
        }
        .frame(width: 720, height: 620)
        .background(V2Theme.sidebarBackground)
        .task(id: currentScopePageID) {
            await loadScopedTranscript()
        }
        .onChange(of: initialContext) { _, next in
            activeContext = next
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                V2AgentAvatarView(agentName: "Chief of Staff", size: 28)

                Text(activeContext != nil ? "Task Chat" : "Chief of Staff")
                    .font(V2Theme.titleLarge)
                    .foregroundStyle(V2Theme.textPrimary)

                Picker("Model", selection: $selectedModel) {
                    ForEach(V2GeminiChatModel.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 132)
                .disabled(isRunning)

                Spacer()

                V2GhostButton(
                    title: "New chat",
                    systemImage: "square.and.pencil",
                    compact: true,
                    disabled: isRunning || messages.isEmpty
                ) {
                    startNewChat()
                }

                V2IconCircleButton(
                    systemImage: "xmark",
                    size: 28,
                    iconSize: 11,
                    helpText: "Close (Esc)"
                ) {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
            }

            Text(
                activeContext != nil
                    ? "Chat with Chief of Staff about this task. Sees your full TaskBoard plus live Slack, Fireflies calls, Acme Analytics, Calendar, and brain."
                    : "Your executive Chief of Staff. Knows every open and completed task on your board plus live Slack, Fireflies calls, Acme Analytics, Calendar, and brain."
            )
            .font(V2Theme.meta)
            .foregroundStyle(V2Theme.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Circle()
                    .fill(V2Theme.doneGreen)
                    .frame(width: 6, height: 6)
                Text("Live context: TaskBoard (\(model.items.filter { $0.status != .done && $0.status != .archived }.count) open) · Slack · Fireflies · Acme Analytics · Calendar · Brain")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("Brain host")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.36), lineWidth: 1))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(V2Theme.border, lineWidth: 1)
            )

            if let ctx = activeContext {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text("About: \(ctx.title)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(V2Theme.snappy) {
                            activeContext = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Switch to general chat")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(V2Theme.border, lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Transcript

    private var transcriptSection: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    if messages.isEmpty && !isRunning {
                        VStack(spacing: 12) {
                            V2AgentAvatarView(agentName: "Chief of Staff", size: 40)
                            Text(
                                activeContext != nil
                                    ? "Fresh chat for this task. Ask Chief of Staff anything below."
                                    : "Ask Chief of Staff about any client, pending tasks, completed work, Slack, or recent calls."
                            )
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textTertiary)
                            .multilineTextAlignment(.center)

                            if activeContext == nil {
                                let starters = [
                                    "What needs my attention most today?",
                                    "Did we finish everything for Beacon Care?",
                                    "Do we have anything pending for Northstar?",
                                    "Any overdue client replies or follow-ups?"
                                ]
                                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(starters, id: \.self) { suggestion in
                                        Button {
                                            promptText = suggestion
                                            sendGeminiChat()
                                        } label: {
                                            Text(suggestion)
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundStyle(V2Theme.textSecondary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(V2Theme.surface, in: Capsule())
                                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .frame(maxWidth: 520)
                                .padding(.top, 4)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else {
                        ForEach(messages) { message in
                            chatBubble(message)
                        }

                        if isRunning {
                            HStack(alignment: .center, spacing: 9) {
                                V2ChatSpeakerAvatarView(
                                    speakerName: taggedAgent?.displayName ?? "Gemini",
                                    size: 24
                                )

                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(V2Theme.focusBlue)
                                    Text(runningLabel)
                                        .font(V2Theme.meta)
                                        .foregroundStyle(V2Theme.textSecondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                                Spacer(minLength: 76)
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("chief-transcript-end")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .background(V2Theme.windowBackground)
            .onChange(of: messages.count) {
                withAnimation(V2Theme.snappy) {
                    proxy.scrollTo("chief-transcript-end", anchor: .bottom)
                }
            }
            .onChange(of: isRunning) {
                withAnimation(V2Theme.snappy) {
                    proxy.scrollTo("chief-transcript-end", anchor: .bottom)
                }
            }
            .onAppear {
                if !messages.isEmpty {
                    proxy.scrollTo("chief-transcript-end", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func chatBubble(_ message: V2LocalChatMessage) -> some View {
        let timeLabel = V2ChiefFormatting.localTime(from: message.ts)

        if message.isUser {
            HStack {
                Spacer(minLength: 76)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(message.text)
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(
                            V2Theme.surface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
                        )

                    if let timeLabel {
                        Text("You · \(timeLabel)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.trailing, 4)
                    }
                }
            }
        } else {
            let speakerName = message.role == "chief" ? "Chief of Staff" : "Gemini"
            let avatarSpeaker: String = {
                if let label = message.modelLabel?.lowercased() {
                    if label.contains("claude") { return "Claude" }
                    if label.contains("codex") || label.contains("gpt") || label.contains("openai") { return "Codex" }
                    if label.contains("gemini") || label.contains("fast") || label.contains("deep") { return "Gemini" }
                }
                return speakerName
            }()
            let extracted = V2ChatContentParser.extractChatContent(from: message.text, entryID: message.id)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    V2ChatSpeakerAvatarView(speakerName: avatarSpeaker, modelHint: message.modelLabel, size: 24)
                    Text(speakerName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if let label = message.modelLabel, !label.isEmpty {
                        Text("· \(label)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    if let timeLabel {
                        Text("· \(timeLabel)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(extracted.prose.isEmpty ? message.text : extracted.prose, forType: .string)
                        copiedMessageID = message.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            if copiedMessageID == message.id { copiedMessageID = nil }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copiedMessageID == message.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10, weight: .medium))
                            Text(copiedMessageID == message.id ? "Copied" : "Copy")
                                .font(V2Theme.micro)
                        }
                        .foregroundStyle(copiedMessageID == message.id ? V2Theme.doneGreen : V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 10) {
                    if !extracted.prose.isEmpty {
                        V2RichMarkdownView(rawMarkdown: extracted.prose, agentName: speakerName, compact: false)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                V2Theme.surface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                            )
                    }

                    if let inlineDraft = extracted.interactiveDraft {
                        chiefInlineDraftCard(inlineDraft, messageID: message.id)
                    } else if let snippet = extracted.snippetDraft {
                        V2CopyableDraftSnippetCard(snippet: snippet)
                    }
                }
                .padding(.leading, 32)
            }
            .padding(.trailing, 24)
        }
    }

    @ViewBuilder
    private func chiefInlineDraftCard(_ draft: V2InlineChatDraft, messageID: String) -> some View {
        switch draft {
        case let .email(email):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text("Email draft (review before sending)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(email.clipboardText, forType: .string)
                        copiedDraftID = messageID
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            if copiedDraftID == messageID { copiedDraftID = nil }
                        }
                    } label: {
                        Label(copiedDraftID == messageID ? "Copied" : "Copy draft", systemImage: copiedDraftID == messageID ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(copiedDraftID == messageID ? V2Theme.doneGreen : V2Theme.focusBlue)
                    }
                    .buttonStyle(.plain)

                    if let toAddr = email.validToAddresses.first {
                        Button {
                            var comps = URLComponents()
                            comps.scheme = "mailto"
                            comps.path = toAddr
                            comps.queryItems = [
                                URLQueryItem(name: "subject", value: email.subject),
                                URLQueryItem(name: "body", value: email.cleanBody)
                            ]
                            if let url = comps.url {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Label("Open in Mail", systemImage: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !email.to.isEmpty {
                    Text("To: \(email.to.joined(separator: ", "))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .textSelection(.enabled)
                }
                if !email.subject.isEmpty {
                    Text("Subject: \(email.subject)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                }
                Divider()
                Text(email.cleanBody)
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
            }
            .padding(12)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
            )

        case let .slack(slack):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "number")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text("Slack draft · \(slack.displayHeader)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(slack.cleanBody, forType: .string)
                        copiedDraftID = messageID
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            if copiedDraftID == messageID { copiedDraftID = nil }
                        }
                    } label: {
                        Label(copiedDraftID == messageID ? "Copied" : "Copy message", systemImage: copiedDraftID == messageID ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(copiedDraftID == messageID ? V2Theme.doneGreen : V2Theme.focusBlue)
                    }
                    .buttonStyle(.plain)
                }
                Divider()
                Text(slack.cleanBody)
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
            }
            .padding(12)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
            )
        }
    }

    // MARK: - Result Row

    private func resultRow(_ result: V2ChiefAskResponse) -> some View {
        let assignedLabel = result.decision?.displayAssignedLabel
        let reasons = Array((result.decision?.reasons ?? []).prefix(3))
        let hasCardTarget = (result.pageID?.isEmpty == false) || (result.url?.isEmpty == false)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let assignedLabel {
                    V2Chip(
                        text: "🤖 \(V2PlainText.humanize(assignedLabel))",
                        color: V2Theme.focusBlue,
                        background: V2Theme.focusTintFill,
                        border: V2Theme.focusBlue.opacity(0.28)
                    )
                } else {
                    V2Chip(
                        text: "✅ Assigned",
                        color: V2Theme.doneGreen,
                        background: V2Theme.doneGreen.opacity(0.12),
                        border: V2Theme.doneGreen.opacity(0.28)
                    )
                }

                Spacer(minLength: 8)

                if hasCardTarget {
                    V2SecondaryButton(
                        title: "Open task",
                        systemImage: "arrow.up.right.square",
                        compact: true
                    ) {
                        onOpenCard(result.pageID, result.url)
                    }
                }
            }

            if !reasons.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                        Text("• \(V2PlainText.humanize(reason))")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Composer

    private var composerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            V2ChatContextTagsBar(
                taggedAgent: taggedAgent,
                taggedTaskTitle: activeContext?.title,
                taggedClient: taggedClient,
                onClearAgent: {
                    withAnimation(V2Theme.snappy) { taggedAgent = nil }
                },
                onClearTask: {
                    withAnimation(V2Theme.snappy) { activeContext = nil }
                },
                onClearClient: {
                    withAnimation(V2Theme.snappy) { taggedClient = nil }
                }
            )

            ZStack(alignment: .topLeading) {
                V2MultilineComposer(
                    text: $promptText,
                    isFocused: $composerFocused,
                    focusNonce: composerFocusNonce,
                    isEnabled: !isRunning,
                    allowAutoFocus: true,
                    minHeight: 36,
                    maxHeight: 128,
                    measuredHeight: $composerHeight,
                    onSubmit: {
                        if canSubmit {
                            sendGeminiChat()
                        }
                    }
                )
                .frame(height: composerHeight)

                if promptText.isEmpty {
                    Text(
                        taggedAgent != nil
                            ? "Instructions for @\(taggedAgent!.displayName)…"
                            : (activeContext != nil
                                ? "Ask Chief of Staff about this task…"
                                : "Ask Chief of Staff anything (checks live Slack, calls & brain)…")
                    )
                    .font(.system(size: 13.5))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(.leading, 9)
                    .padding(.top, 7)
                    .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(composerFocused ? V2Theme.focusBlue.opacity(0.8) : V2Theme.borderStrong, lineWidth: composerFocused ? 1.25 : 1)
            )

            HStack(spacing: 8) {
                Button {
                    V2SharedAgentRoster.shared.loadIfNeeded()
                    showAgentPicker.toggle()
                } label: {
                    HStack(spacing: 5) {
                        if let agent = taggedAgent {
                            V2AgentAvatarView(
                                agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                                size: 15
                            )
                            Text("@\(agent.displayName)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                                .lineLimit(1)
                        } else {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.system(size: 11, weight: .medium))
                            Text("Assign to agent")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .foregroundStyle(taggedAgent != nil ? V2Theme.focusBlue : V2Theme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(taggedAgent != nil ? V2Theme.focusBlue.opacity(0.42) : V2Theme.border, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isRunning)
                .help("Pick an agent to tag on this chat or assign work to")
                .popover(isPresented: $showAgentPicker, arrowEdge: .top) {
                    V2AgentPickerPopover(
                        selectedAgent: taggedAgent,
                        allowAutoOption: true
                    ) { chosen in
                        withAnimation(V2Theme.snappy) {
                            taggedAgent = chosen
                        }
                        showAgentPicker = false
                    }
                }

                Button {
                    showContextPicker.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "tag")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("Task / Client")
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .foregroundStyle((activeContext != nil || taggedClient != nil) ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder((activeContext != nil || taggedClient != nil) ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isRunning)
                .help("Tag a specific task or client onto this conversation")
                .popover(isPresented: $showContextPicker, arrowEdge: .top) {
                    V2ContextPickerPopover(
                        model: model,
                        selectedTaskID: activeContext.flatMap { ctx in
                            model.items.first(where: { model.notionPageID(for: $0) == ctx.pageID })?.id
                        },
                        selectedClient: taggedClient,
                        onSelectTask: { taskRef in
                            withAnimation(V2Theme.snappy) {
                                activeContext = V2ChiefContext(pageID: taskRef.pageID, title: taskRef.title)
                            }
                            showContextPicker = false
                        },
                        onSelectClient: { client in
                            withAnimation(V2Theme.snappy) {
                                taggedClient = client
                            }
                            showContextPicker = false
                        }
                    )
                }

                Spacer(minLength: 8)

                if let agent = taggedAgent {
                    V2SecondaryButton(
                        title: "Dispatch to \(agent.displayName)",
                        systemImage: "paperplane",
                        compact: true,
                        disabled: !canSubmit
                    ) {
                        delegateToChiefAgent()
                    }
                    .help("Assign this request as a background task directly to @\(agent.displayName)")
                } else {
                    V2GhostButton(
                        title: "Dispatch task",
                        systemImage: "paperplane",
                        compact: true,
                        disabled: !canSubmit
                    ) {
                        delegateToChiefAgent()
                    }
                    .help("Route this request as a background task via Chief of Staff")
                }

                V2PrimaryButton(
                    title: isRunning ? "Thinking…" : "Send",
                    systemImage: "arrow.up.circle.fill",
                    disabled: !canSubmit
                ) {
                    sendGeminiChat()
                }
            }
        }
    }

    // MARK: - Actions

    private func loadScopedTranscript() async {
        loadingTranscript = true
        defer { loadingTranscript = false }
        let pageID = currentScopePageID
        messages = await V2GeminiChatService.shared.loadMessages(pageID: pageID)
        lastResult = nil
        errorMessage = nil
    }

    private func startNewChat() {
        let pageID = currentScopePageID
        messages = []
        lastResult = nil
        errorMessage = nil
        Task {
            await V2GeminiChatService.shared.clearMessages(pageID: pageID)
        }
    }

    private func buildTaskSnapshot() async -> V2TaskChatSnapshot? {
        guard let ctx = activeContext else { return nil }
        let pageID = ctx.validPageID
        let matchedItem: TodoItem? = {
            if let pageID {
                if let rec = model.records.values.first(where: { $0.notionPageID?.caseInsensitiveCompare(pageID) == .orderedSame }),
                   let item = model.items.first(where: { $0.id == rec.id }) {
                    return item
                }
            }
            return model.items.first(where: { $0.title == ctx.title })
        }()

        var threadSummary: String? = nil
        if let pageID, let inspection = try? await V2RevisionService.shared.inspectPage(pageID: pageID, forceRefresh: false) {
            let lines = inspection.liveStatus.conversation.suffix(8).compactMap { entry -> String? in
                switch entry.kind {
                case let .alexDecision(label, text):
                    return "Alex (\(label)): \(text)"
                case let .agentMessage(agent, text):
                    return "\(agent): \(text)"
                case let .agentQuestion(q):
                    return "Question: \(q.question)"
                case let .systemRow(text):
                    return text
                }
            }
            if !lines.isEmpty {
                threadSummary = lines.joined(separator: "\n")
            }
        }

        return V2TaskChatSnapshot(
            title: matchedItem?.title ?? ctx.title,
            status: matchedItem?.status.rawValue ?? "open",
            origin: matchedItem?.displayOrigin.rawValue ?? "unknown",
            kind: matchedItem?.kind.rawValue ?? "task",
            client: matchedItem?.client,
            person: matchedItem.flatMap { model.person(for: $0) },
            due: matchedItem?.due.map { V2ConnectionsHelper.localDateTime($0) },
            sourceURL: matchedItem?.urlString,
            notes: matchedItem?.notes,
            proposedAction: matchedItem?.proposedAction,
            notionThreadSummary: threadSummary
        )
    }

    private func composedOutgoingText(_ raw: String, forDelegation: Bool) -> String {
        var prefixes: [String] = []
        if let agent = taggedAgent {
            prefixes.append(forDelegation ? "Assign to @\(agent.displayName) (\(agent.rawName))" : "@\(agent.displayName)")
        }
        if let client = taggedClient, !client.isEmpty {
            prefixes.append("[Client: \(client)]")
        }
        guard !prefixes.isEmpty else { return raw }
        return "\(prefixes.joined(separator: " "))\n\(raw)"
    }

    private func sendGeminiChat() {
        let rawText = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty, !isRunning else { return }
        let text = composedOutgoingText(rawText, forDelegation: false)

        let scopePageID = currentScopePageID
        let scopeKey = currentScopeKey
        let chosenModel = selectedModel
        let chosenClient = taggedClient
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let userMsg = V2LocalChatMessage(
            id: "alex-\(UUID().uuidString)",
            ts: nowISO,
            role: "alex",
            text: text,
            modelLabel: nil
        )
        let priorHistory = messages

        // Show Your bubble immediately and clear the composer, just like ChatGPT/Claude.
        promptText = ""
        errorMessage = nil
        messages.append(userMsg)
        inFlightScopes.insert(scopeKey)
        runningLabel = "Chief of Staff is checking your TaskBoard, Slack & brain..."

        // Snapshot full live TaskBoard state (open tasks, recent completions, active agents, matched clients)
        let boardSnapshot = V2BoardContextBuilder.build(
            from: model,
            userMessage: rawText,
            taggedClient: chosenClient
        )

        Task {
            defer { inFlightScopes.remove(scopeKey) }
            let savedBefore = priorHistory + [userMsg]
            await V2GeminiChatService.shared.saveMessages(savedBefore, pageID: scopePageID)
            var snapshot = await buildTaskSnapshot()
            if snapshot == nil, let chosenClient, !chosenClient.isEmpty {
                snapshot = V2TaskChatSnapshot(
                    title: "Client context: \(chosenClient)",
                    status: "open",
                    origin: "Chief of Staff",
                    kind: "task",
                    client: chosenClient,
                    person: nil,
                    due: nil,
                    sourceURL: nil,
                    notes: nil,
                    proposedAction: nil,
                    notionThreadSummary: nil
                )
            }
            do {
                let reply = try await V2GeminiChatService.shared.send(
                    userMessage: text,
                    history: priorHistory,
                    task: snapshot,
                    boardContext: boardSnapshot,
                    model: chosenModel
                )
                let replyMsg = V2LocalChatMessage(
                    id: "chief-\(UUID().uuidString)",
                    ts: ISO8601DateFormatter().string(from: Date()),
                    role: "chief",
                    text: reply,
                    modelLabel: "Gemini · \(chosenModel.label)"
                )
                await V2GeminiChatService.shared.saveMessages(savedBefore + [replyMsg], pageID: scopePageID)
                if currentScopePageID == scopePageID {
                    messages.append(replyMsg)
                }
            } catch {
                if currentScopePageID == scopePageID {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func delegateToChiefAgent() {
        let rawText = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty, !isRunning else { return }
        let text = composedOutgoingText(rawText, forDelegation: true)
        let assignedName = taggedAgent?.displayName

        let scopePageID = currentScopePageID
        let scopeKey = currentScopeKey
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let userMsg = V2LocalChatMessage(
            id: "alex-\(UUID().uuidString)",
            ts: nowISO,
            role: "alex",
            text: text,
            modelLabel: nil
        )
        let savedBefore = messages + [userMsg]

        promptText = ""
        errorMessage = nil
        messages.append(userMsg)
        inFlightScopes.insert(scopeKey)
        runningLabel = assignedName != nil ? "Assigning to \(assignedName!)…" : "Assigning to an agent…"

        Task {
            defer { inFlightScopes.remove(scopeKey) }
            await V2GeminiChatService.shared.saveMessages(savedBefore, pageID: scopePageID)
            do {
                let response = try await V2ChiefService.shared.ask(
                    text: text,
                    pageID: scopePageID,
                    isTest: false
                )
                model.syncNow()

                let replyText = (response.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? response.reply!
                    : "Assigned to an agent."
                let replyMsg = V2LocalChatMessage(
                    id: "chief-\(UUID().uuidString)",
                    ts: ISO8601DateFormatter().string(from: Date()),
                    role: "chief",
                    text: replyText,
                    modelLabel: "Chief of Staff"
                )
                await V2GeminiChatService.shared.saveMessages(savedBefore + [replyMsg], pageID: scopePageID)
                if currentScopePageID == scopePageID {
                    lastResult = response
                    taggedAgent = nil
                    messages.append(replyMsg)
                }
            } catch {
                if currentScopePageID == scopePageID {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Self-Test (--selftest-chief)

enum V2ChiefSelfTest {
    static func run() -> [String] {
        var failures: [String] = []

        // 1. V2Assignment.parse
        if let parsed = V2Assignment.parse("Assigned to: Research Agent via Codex") {
            if parsed.agent != "Research Agent" || parsed.engine != "Codex" {
                failures.append("V2Assignment.parse exact mismatch: \(parsed)")
            }
        } else {
            failures.append("V2Assignment.parse failed on exact line")
        }

        let multiline = """
        Summary of work
          assigned to:  Growth Bot  via  Claude Opus
        Step 1 [approve_agent_plan]: Audit pages
        """
        if let parsed = V2Assignment.parse(multiline) {
            if parsed.agent != "Growth Bot" || parsed.engine != "Claude Opus" {
                failures.append("V2Assignment.parse multiline mismatch: \(parsed)")
            }
        } else {
            failures.append("V2Assignment.parse failed on multiline text")
        }

        if V2Assignment.parse("Assigned to: Someone without engine") != nil {
            failures.append("V2Assignment.parse should return nil without 'via'")
        }

        // 2. Page ID validation
        if V2ChiefService.validatePageID("11111111-2222-3333-4444-555555555501") == nil {
            failures.append("validatePageID rejected valid UUID")
        }
        if V2ChiefService.validatePageID("11111111222233334444555555555501") == nil {
            failures.append("validatePageID rejected valid 32-char hex ID")
        }
        if V2ChiefService.validatePageID("76cbe671-3535; rm -rf /") != nil {
            failures.append("validatePageID accepted shell injection payload")
        }
        if V2ChiefService.validatePageID("short") != nil {
            failures.append("validatePageID accepted short string")
        }

        // 3. Host detection
        if !V2ChiefService.isLocalBrainHost("My-MacBook.local") {
            failures.append("isLocalBrainHost returned false for My-MacBook.local")
        }
        if !V2ChiefService.isLocalBrainHost("Brain-Host") {
            failures.append("isLocalBrainHost returned false for Brain-Host")
        }

        // 4. Tolerant JSON decoding (ask + chat)
        let askJSON = """
        {"ok":true,"run_id":"run-1","page_id":"11111111-2222-3333-4444-555555555501","url":"https://www.notion.so/test","reply":"On it.","decision":{"assigned_label":"SEO Agent via Codex","agent":{"name":"SEO Agent"},"engine":"Codex","reasons":["Matches SEO domain","Has GSC access"]}}
        """
        if let decoded = V2ChiefService.decodeTolerant(V2ChiefAskResponse.self, from: Data(askJSON.utf8)) {
            if !decoded.ok || decoded.decision?.displayAssignedLabel != "SEO Agent via Codex" || decoded.decision?.reasons.count != 2 {
                failures.append("V2ChiefAskResponse full decode mismatch: \(decoded)")
            }
        } else {
            failures.append("V2ChiefAskResponse failed to decode full payload")
        }

        let partialAskJSON = #"{"ok":true,"reply":"Done"}"#
        if let partial = V2ChiefService.decodeTolerant(V2ChiefAskResponse.self, from: Data(partialAskJSON.utf8)) {
            if !partial.ok || partial.reply != "Done" || partial.decision != nil {
                failures.append("V2ChiefAskResponse partial decode mismatch: \(partial)")
            }
        } else {
            failures.append("V2ChiefAskResponse failed to decode partial payload")
        }

        let chatJSON = #"[{"ts":"2026-11-23T14:05:00Z","role":"alex","text":"Check Solis Pay"},{"role":"chief","text":"Assigned to SEO Agent"}]"#
        if let chat = V2ChiefService.decodeTolerant([V2ChiefChatMessage].self, from: Data(chatJSON.utf8)) {
            if chat.count != 2 || !chat[0].isUser || chat[1].isUser {
                failures.append("V2ChiefChatMessage decode mismatch: \(chat)")
            }
        } else {
            failures.append("V2ChiefChatMessage failed to decode array")
        }

        // 5. HH:mm formatting
        let utcTZ = TimeZone(secondsFromGMT: 0)!
        let plusOneTZ = TimeZone(secondsFromGMT: 3600)!
        if V2ChiefFormatting.localTime(from: "2026-11-23T14:05:00Z", timeZone: utcTZ) != "14:05" {
            failures.append("UTC time mismatch: \(String(describing: V2ChiefFormatting.localTime(from: "2026-11-23T14:05:00Z", timeZone: utcTZ)))")
        }
        if V2ChiefFormatting.localTime(from: "2026-07-15T14:05:00Z", timeZone: plusOneTZ) != "15:05" {
            failures.append("UTC+1 time mismatch: \(String(describing: V2ChiefFormatting.localTime(from: "2026-07-15T14:05:00Z", timeZone: plusOneTZ)))")
        }

        // 6. V2ActionClassifier ignores "Assigned to:" lines
        let assignedOnlyItem = TodoItem(title: "Solis Pay follow-up")
        let classifiedOnly = V2ActionClassifier.classifyUncached(
            item: assignedOnlyItem,
            record: nil,
            parsed: nil,
            rawText: "Assigned to: Research Agent via Codex",
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if !classifiedOnly.steps.isEmpty {
            failures.append("Assigned to line should not create an action step, got \(classifiedOnly.steps)")
        }

        let classifiedWithStep = V2ActionClassifier.classifyUncached(
            item: assignedOnlyItem,
            record: nil,
            parsed: nil,
            rawText: "Assigned to: Research Agent via Codex\n- Check GSC impressions",
            agentName: "TaskBoard Brain",
            messages: [],
            sentReceipt: nil
        )
        if classifiedWithStep.steps.count != 1 || classifiedWithStep.steps[0].title != "Check GSC impressions" {
            failures.append("Expected single step 'Check GSC impressions', got \(classifiedWithStep.steps)")
        }

        // 7. Per-task Gemini chat scope isolation & prompt construction
        if V2GeminiChatService.scopeKey(for: nil) != "general" {
            failures.append("Expected 'general' scope key for nil pageID")
        }
        if V2GeminiChatService.scopeKey(for: "11111111-2222-3333-4444-555555555507") != "11111111-2222-3333-4444-555555555507" {
            failures.append("Expected lowercased pageID scope key")
        }
        let sampleSnap = V2TaskChatSnapshot(
            title: "SocialCo (partner) (Devon): Follow up",
            status: "needs_me",
            origin: "TaskBoard Brain",
            kind: "follow_up",
            client: "SocialCo (partner)",
            person: "Devon",
            due: nil,
            sourceURL: nil,
            notes: "Video note",
            proposedAction: "Watch video and reply",
            notionThreadSummary: nil
        )
        let builtPrompt = V2GeminiChatService.buildPrompt(
            userMessage: "What do I owe Devon here?",
            history: [],
            task: sampleSnap,
            brainContext: "### NOW\nFocus on client delivery."
        )
        if !builtPrompt.contains("Chief of Staff") || !builtPrompt.contains("SocialCo (partner) (Devon)") || !builtPrompt.contains("What do I owe Devon here?") {
            failures.append("V2GeminiChatService.buildPrompt missing required prefix, task title, or user message")
        }
        if builtPrompt.contains("Do not run tools") || !builtPrompt.contains("MCP") {
            failures.append("V2GeminiChatService.buildPrompt must enable MCP tools instead of forbidding tools")
        }
        // 7b. Fast card-chat routing: change orders bypass slow MCP startup; Slack/Fireflies queries enable live tools
        if V2GeminiChatService.cardChatNeedsLiveTools("Make these 5 design changes to the Beacon Care preview page") {
            failures.append("cardChatNeedsLiveTools should be false for pure page change orders (fast 3s path)")
        }
        if !V2GeminiChatService.cardChatNeedsLiveTools("Check Taylor convo on Slack and grab Chris's email") {
            failures.append("cardChatNeedsLiveTools should be true when Slack lookup is asked")
        }
        if V2CardChatStore.canonicalKey(pageID: "11111111-2222-3333-4444-555555555503", taskID: "local-1") != "11111111-2222-3333-4444-555555555503" {
            failures.append("V2CardChatStore.canonicalKey did not normalize pageID")
        }

        // 8. Card chat delegation marker parsing & stripping
        let delegatedRaw = """
        Sure thing. I'm handing this to Chief of Staff to draft a Slack DM to Mateo Silva asking if Sam sent feedback (draft-only for your review).
        [[DELEGATE: Draft a Slack DM to Mateo Silva asking whether he received feedback from Sam on the branded comments before Alex emails Sam]]
        """
        let parsedDel = V2GeminiChatService.parseCardChatReply(delegatedRaw)
        if parsedDel.reply.contains("[[DELEGATE") || !parsedDel.reply.contains("Mateo Silva") {
            failures.append("parseCardChatReply leaked marker or lost reply text: \(parsedDel)")
        }
        if parsedDel.delegateInstruction?.contains("Draft a Slack DM to Mateo Silva") != true {
            failures.append("parseCardChatReply failed to extract delegateInstruction: \(parsedDel)")
        }

        let qaRaw = "Sam left two comments on the Brand Accounts tab yesterday.\n[[NO_DELEGATE]]"
        let parsedQA = V2GeminiChatService.parseCardChatReply(qaRaw)
        if parsedQA.delegateInstruction != nil || parsedQA.reply != "Sam left two comments on the Brand Accounts tab yesterday." {
            failures.append("parseCardChatReply failed on NO_DELEGATE: \(parsedQA)")
        }

        // 9. V2LiveStatusParser renders Revision request + Message from Gemini natively in conversation
        let convStatus = V2LiveStatusParser.parse(fromLines: [
            "## Revision request (2026-11-23 14:34)",
            "Can you message Mateo Silva on Slack?",
            "## Message from Gemini (2026-11-23 14:34)",
            "On it. I've asked Chief of Staff to draft that Slack DM for you."
        ])
        if convStatus.conversation.count != 2 {
            failures.append("Expected 2 conversation entries for Revision request + Gemini reply, got \(convStatus.conversation.count)")
        }

        // 10. Misplaced "Agent notes / sources" toggle must NEVER swallow email or Slack draft bodies
        let velomotoRaw = """
        Agent's take:
        • The community launch date is the only open item.
        Action: Send Elena a reply asking for the VeloMoto launch window
        Step 1 [send_email]: Send Elena a reply asking for the VeloMoto launch window
        To: Elena Novak elena@velomoto.example
        Subject: Re: Our team is getting bigger
        Agent notes / sources
        Hey Elena,
        Do you have a target date for launching the VeloMoto community?
        Thanks,
        Alex
        """
        let velomotoItem = TodoItem(title: "VeloMoto (Elena Novak): Check launch date")
        if let parsedVelo = V2DraftParser.parseUncached(item: velomotoItem, overrideRaw: velomotoRaw),
           case let .email(email) = parsedVelo.kind {
            if !email.validToAddresses.contains("elena@velomoto.example") || !email.body.contains("Hey Elena,") {
                failures.append("VeloMoto misplaced toggle broke email parse: to=\(email.to) body=\(email.body)")
            }
        } else {
            failures.append("VeloMoto misplaced toggle failed to parse as email")
        }

        let brightdeskRaw = """
        Agent's take:
        • Verify both preview edits before sending.
        Action: Verify both preview edits, then DM Claire
        Step 1 [send_slack]: Send Slack message to Claire Brooks (Verify both preview edits, then DM Claire)
        Agent notes / sources
        Channel type: Slack DM
        DM: Claire Brooks
        Hey Claire,
        Is your manager happy for us to publish the numbers in the case study?
        """
        let brightdeskItem = TodoItem(title: "BrightDesk (Claire Brooks): Follow up")
        if let parsedBD = V2DraftParser.parseUncached(item: brightdeskItem, overrideRaw: brightdeskRaw),
           case let .slack(slack) = parsedBD.kind {
            if slack.body.contains("Step 1") || !slack.body.contains("Hey Claire,") {
                failures.append("BrightDesk Slack body leaked Step 1 or lost message: \(slack.body)")
            }
            if slack.recipientName != "Claire Brooks" || slack.displayHeader.hasPrefix("#") {
                failures.append("BrightDesk Slack DM header/recipient wrong: recipient=\(String(describing: slack.recipientName)) header=\(slack.displayHeader)")
            }
        } else {
            failures.append("BrightDesk Slack card failed to parse as Slack draft")
        }

        // 11. Slack DM target parsing ("DM to Mateo Silva") + user matching against single-name Slack profile
        let gtRaw = """
        Channel type: Slack
        Workspace: Acme Analytics
        Channel: DM to Mateo Silva

        Hey Mateo, have you received any feedback from Sam yet?
        """
        let gtItem = TodoItem(title: "GlobalTeam (Sam)")
        if let parsedGT = V2DraftParser.parseUncached(item: gtItem, overrideRaw: gtRaw),
           case let .slack(gtSlack) = parsedGT.kind {
            if gtSlack.recipientName != "Mateo Silva" || gtSlack.displayHeader != "DM with Mateo Silva" {
                failures.append("GlobalTeam DM target mismatch: recipient=\(String(describing: gtSlack.recipientName)) header=\(gtSlack.displayHeader)")
            }
        } else {
            failures.append("GlobalTeam Slack DM failed to parse")
        }

        let fakeMembers: [[String: Any]] = [
            ["id": "U01EXAMPLE4", "deleted": false, "is_bot": false, "name": "team", "real_name": "Alex Morgan", "profile": ["real_name": "Alex Morgan", "display_name": ""]],
            ["id": "U01EXAMPLE6", "deleted": false, "is_bot": false, "name": "mateo", "real_name": "Mateo", "profile": ["real_name": "Mateo", "display_name": "Mateo"]]
        ]
        if V2SlackClient.matchUserID(query: "DM to Mateo Silva", in: fakeMembers) != "U01EXAMPLE6" {
            failures.append("V2SlackClient.matchUserID failed to match 'DM to Mateo Silva' to U01EXAMPLE6")
        }

        // 12. Inline chat Slack draft extraction from Gemini reply + stored Notion conversation block
        let inlineRaw = """
        I drafted a quick Slack DM to Mateo Silva below. Review and send it whenever you're ready.
        [[SLACK_DRAFT]]
        Channel type: Slack DM
        Workspace: Acme Analytics
        Channel: DM with Mateo Silva

        Hey Mateo, quick check on r/WellnessRetreats for Summit Retreats. What is the status?
        [[/SLACK_DRAFT]]
        [[NO_DELEGATE]]
        """
        let parsedInline = V2GeminiChatService.parseCardChatReply(inlineRaw)
        if parsedInline.delegateInstruction != nil || parsedInline.inlineDraftBlock == nil {
            failures.append("parseCardChatReply failed to extract inline Slack draft block: \(parsedInline)")
        }
        let extractedInline = V2GeminiChatService.extractInlineDraft(from: parsedInline.combinedConversationText)
        if case let .slack(inlineSlack) = extractedInline.draft {
            if inlineSlack.recipientName != "Mateo Silva" || !inlineSlack.cleanBody.contains("r/WellnessRetreats") {
                failures.append("extractInlineDraft mismatch: recipient=\(String(describing: inlineSlack.recipientName)) body=\(inlineSlack.cleanBody)")
            }
            if extractedInline.prose.contains("---DRAFT---") || extractedInline.prose.contains("SLACK_DRAFT") {
                failures.append("extractInlineDraft leaked marker into prose: \(extractedInline.prose)")
            }
        } else {
            failures.append("extractInlineDraft failed to parse inline Slack draft")
        }

        return failures
    }
}
#endif
