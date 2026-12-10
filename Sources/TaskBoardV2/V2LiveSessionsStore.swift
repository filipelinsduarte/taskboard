#if os(macOS)
import AppKit
import Foundation
import Network
import Observation
import os
import Shared
import SwiftUI

struct V2LiveActivityStep: Codable, Identifiable, Equatable, Sendable {
    let ts: String
    let phase: String
    let label: String

    var id: String { "\(ts)|\(label)" }

    var shortTime: String {
        guard let date = V2LiveSessionsStore.parseISO(ts) else { return "" }
        return V2ConnectionsHelper.localShortTime(date)
    }
}

struct V2LiveAgentSession: Codable, Identifiable, Equatable, Sendable {
    let sid: String
    let pageID: String
    let title: String
    let status: String
    let resultStatus: String?
    let agentName: String
    let engine: String
    let model: String
    let engineDisplay: String
    let pillar: String
    let proactive: Bool
    let started: String
    let finished: String
    let elapsedSeconds: Int
    let currentActivity: String
    let recentSteps: [V2LiveActivityStep]
    let error: String

    var id: String { sid }

    enum CodingKeys: String, CodingKey {
        case sid
        case pageID = "page_id"
        case title, status
        case resultStatus = "result_status"
        case agentName = "agent_name"
        case engine, model
        case engineDisplay = "engine_display"
        case pillar, proactive, started, finished
        case elapsedSeconds = "elapsed_s"
        case currentActivity = "current_activity"
        case recentSteps = "recent_steps"
        case error
    }

    var isActive: Bool {
        status == "running" || status == "queued"
    }

    var startedDate: Date? {
        V2LiveSessionsStore.parseISO(started)
    }

    var friendlyAgent: String {
        V2PlainText.friendlyAgentName(agentName.isEmpty ? "Chief of Staff" : agentName)
    }

    var displayActivity: String {
        let trimmed = currentActivity.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let last = recentSteps.last?.label, !last.isEmpty { return last }
        return status == "queued" ? "Queued on Brain host" : "Working on this task"
    }
}

struct V2AgentReviewItem: Codable, Identifiable, Equatable, Sendable {
    let pageID: String
    let title: String
    let agent: String
    let pillar: String
    let proactive: Bool
    let hasDraft: Bool
    let engineDisplay: String
    let summaryPoints: [String]
    let url: String
    let sid: String
    let completedAt: String
    let completedTs: Double?

    var id: String { pageID }

    enum CodingKeys: String, CodingKey {
        case pageID = "page_id"
        case title, agent, pillar, proactive
        case hasDraft = "has_draft"
        case engineDisplay = "engine_display"
        case summaryPoints = "summary_points"
        case url, sid
        case completedAt = "completed_at"
        case completedTs = "completed_ts"
    }

    var friendlyAgent: String {
        V2PlainText.friendlyAgentName(agent.isEmpty ? "Chief of Staff" : agent)
    }

    var pillarLabel: String {
        switch pillar.lowercased() {
        case "sales": return "Getting customers"
        case "distribution": return "Distribution"
        case "support": return "Customer support"
        default: return proactive ? "Proactive idea" : "Agent completed"
        }
    }

    var completedShortTime: String? {
        guard let date = V2LiveSessionsStore.parseISO(completedAt) else { return nil }
        return V2ConnectionsHelper.localDateTime(date)
    }
}

struct V2DeliverableItem: Codable, Identifiable, Equatable, Sendable {
    let sid: String
    let pageID: String
    let relPath: String
    let bundleDir: String
    let title: String
    let kind: String
    let bytes: Int
    let updated: String
    let url: String?
    let host: String?
    let port: Int?
    let route: String?
    let repo: String?
    let branch: String?
    let worktree: String?
    let live: Bool?

    init(
        sid: String,
        pageID: String,
        relPath: String,
        bundleDir: String,
        title: String,
        kind: String,
        bytes: Int,
        updated: String,
        url: String? = nil,
        host: String? = nil,
        port: Int? = nil,
        route: String? = nil,
        repo: String? = nil,
        branch: String? = nil,
        worktree: String? = nil,
        live: Bool? = nil
    ) {
        self.sid = sid
        self.pageID = pageID
        self.relPath = relPath
        self.bundleDir = bundleDir
        self.title = title
        self.kind = kind
        self.bytes = bytes
        self.updated = updated
        self.url = url
        self.host = host
        self.port = port
        self.route = route
        self.repo = repo
        self.branch = branch
        self.worktree = worktree
        self.live = live
    }

    var id: String { "\(sid)|\(kind)|\(url ?? relPath)" }

    enum CodingKeys: String, CodingKey {
        case sid
        case pageID = "page_id"
        case relPath = "rel_path"
        case bundleDir = "bundle_dir"
        case title, kind, bytes, updated
        case url, host, port, route, repo, branch, worktree, live
    }

    var isLocalApp: Bool {
        if kind == "local_app" { return true }
        if let u = url?.lowercased(),
           u.hasPrefix("http://localhost:") || u.hasPrefix("http://127.0.0.1:") {
            return true
        }
        return false
    }

    var isHTMLPreview: Bool { !isLocalApp && kind == "html_preview" }
    var isVideo: Bool {
        if isLocalApp { return false }
        if kind == "video" { return true }
        let low = relPath.lowercased()
        return low.hasSuffix(".mp4") || low.hasSuffix(".mov") || low.hasSuffix(".m4v") || low.hasSuffix(".webm")
    }
    var isArchive: Bool {
        if isLocalApp { return false }
        if kind == "archive" { return true }
        let low = relPath.lowercased()
        return low.hasSuffix(".zip") || low.hasSuffix(".tar.gz") || low.hasSuffix(".tgz")
    }
    var isDownloadableFile: Bool {
        !isLocalApp && (isVideo || isArchive || kind == "pdf" || kind == "file")
    }
    var isReadableMarkdown: Bool {
        !isLocalApp && (kind == "research_report" || kind == "draft_markdown" || kind == "document" || relPath.lowercased().hasSuffix(".md"))
    }

    var effectivePort: Int? {
        if let port, (1024...65535).contains(port) { return port }
        if let url, let comps = URLComponents(string: url), let p = comps.port, (1024...65535).contains(p) {
            return p
        }
        return nil
    }

    var effectiveRoute: String {
        if let route, !route.isEmpty {
            return route.hasPrefix("/") ? route : "/\(route)"
        }
        if let url, let comps = URLComponents(string: url) {
            let p = comps.path.isEmpty ? "/" : comps.path
            if let q = comps.percentEncodedQuery, !q.isEmpty {
                return "\(p)?\(q)"
            }
            return p
        }
        return "/"
    }

    var effectiveLocalhostURL: String? {
        guard let p = effectivePort else { return nil }
        return "http://localhost:\(p)\(effectiveRoute)"
    }

    var shortName: String {
        URL(fileURLWithPath: relPath).lastPathComponent
    }

    var updatedDate: Date? {
        V2LiveSessionsStore.parseISO(updated)
    }

    var formattedDate: String? {
        guard let date = updatedDate else { return nil }
        return V2ConnectionsHelper.localDateTime(date)
    }

    private static let shortDateFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_GB")
        df.timeZone = TimeZone(identifier: "UTC") ?? .current
        df.dateFormat = "d MMM"
        return OSAllocatedUnfairLock(initialState: df)
    }()

    var shortDateOnly: String? {
        guard let date = updatedDate else { return nil }
        return Self.shortDateFormatterLock.withLock { $0.string(from: date) }
    }

    /// Extracts a descriptive, human-readable title even when older cached snapshots only had
    /// generic wrapper titles like "HTML Page Preview (deliverables/acmestaff-news-v41-review/index.html)".
    private static func humanizedTitle(fromRelPath relPath: String) -> String {
        let rawParts = relPath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        let skipDirs: Set<String> = ["deliverables", "preview", "site", "pages", "output", "artifacts", "mockup", "deck", "slides", "research"]
        let parts = rawParts.filter { !skipDirs.contains($0.lowercased()) }
        let effective = parts.isEmpty ? rawParts : parts
        guard let last = effective.last else { return relPath }
        let stem = (last as NSString).deletingPathExtension
        let parent = effective.count >= 2 ? effective[effective.count - 2] : ""

        func cleanToken(_ tok: String) -> String {
            let spaced = tok
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "v41", with: "v4.1", options: .caseInsensitive)
            let upperWords: Set<String> = ["uk", "us", "nhs", "ga4", "gsc", "seo", "geo", "ai", "html", "pdf"]
            return spaced.split(separator: " ").map { w in
                let s = String(w)
                let low = s.lowercased()
                if upperWords.contains(low) { return low.uppercased() }
                if low.hasPrefix("v"), low.dropFirst().first?.isNumber == true { return low }
                if let first = s.first, first.isLowercase {
                    return first.uppercased() + s.dropFirst()
                }
                return s
            }.joined(separator: " ")
        }

        let lowStem = stem.lowercased()
        if (lowStem == "index" || lowStem == "preview" || lowStem == "home") && !parent.isEmpty {
            return cleanToken(parent)
        }
        if lowStem == "original" && !parent.isEmpty {
            return "\(cleanToken(parent)) (Original)"
        }
        return cleanToken(stem)
    }

    var displayLabel: String {
        if isLocalApp {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "Local app preview" : V2PlainText.humanize(clean)
        }
        let rawTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowTitle = rawTitle.lowercased()
        let isGenericWrapper = rawTitle.isEmpty
            || lowTitle.hasPrefix("html page preview (")
            || lowTitle.hasPrefix("research report (")
            || lowTitle.hasPrefix("prepared draft & notes (")
            || lowTitle.hasPrefix("document (")
            || lowTitle.hasPrefix("pdf deliverable (")
            || lowTitle == "interactive page preview"
        if !isGenericWrapper {
            return V2PlainText.humanize(rawTitle)
        }
        if kind == "draft_markdown" {
            return "Prepared draft & notes"
        }
        let derived = Self.humanizedTitle(fromRelPath: relPath)
        if !derived.isEmpty {
            return V2PlainText.humanize(derived)
        }
        if isHTMLPreview { return "HTML preview" }
        if kind == "research_report" { return "Research & sources" }
        return shortName
    }

    var friendlySubtitle: String {
        var bits: [String] = []
        if let when = formattedDate { bits.append(when) }
        if isLocalApp {
            if let repo, !repo.isEmpty { bits.append(repo) }
            if let branch, !branch.isEmpty { bits.append(branch) }
            if let p = effectivePort {
                bits.append("localhost:\(p)\(effectiveRoute == "/" ? "" : effectiveRoute)")
            }
            return bits.isEmpty ? "Local web app ready to preview" : bits.joined(separator: " · ")
        }
        if isHTMLPreview {
            bits.append("HTML")
            bits.append(formattedSize)
            return bits.joined(separator: " · ")
        }
        if isVideo {
            bits.append("Video")
            bits.append(formattedSize)
            return bits.joined(separator: " · ")
        }
        if isArchive {
            bits.append("Archive")
            bits.append(formattedSize)
            return bits.joined(separator: " · ")
        }
        if kind == "research_report" {
            bits.append("Research")
            bits.append(formattedSize)
            return bits.joined(separator: " · ")
        }
        if kind == "draft_markdown" {
            bits.append("Draft")
            bits.append(formattedSize)
            return bits.joined(separator: " · ")
        }
        bits.append(formattedSize)
        return bits.joined(separator: " · ")
    }

    var formattedSize: String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }

    var iconName: String {
        if isLocalApp { return "desktopcomputer" }
        if isVideo { return "film.fill" }
        if isArchive { return "doc.zipper" }
        if isHTMLPreview { return "safari.fill" }
        if kind == "pdf" { return "doc.richtext.fill" }
        if kind == "research_report" { return "doc.text.magnifyimmglass" }
        return "doc.text.fill"
    }
}

struct V2MacBookAction: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let status: String?
    let pageID: String?
    let remotePath: String?
    let filename: String?
    let bytes: Int?
    let openAfter: Bool?
    let reveal: Bool?
    let text: String?
    let url: String?
    let label: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, status, filename, bytes, reveal, text, url, label
        case pageID = "page_id"
        case remotePath = "remote_path"
        case openAfter = "open_after"
    }
}

private struct V2LiveSnapshotPayload: Codable {
    let ok: Bool?
    let ts: String?
    let active: [V2LiveAgentSession]?
    let recent: [V2LiveAgentSession]?
    let reviewReady: [V2AgentReviewItem]?
    let deliverablesByPage: [String: [V2DeliverableItem]]?
    let agentSignals: [String: V2AgentCardSignal]?
    let macbookActions: [V2MacBookAction]?

    enum CodingKeys: String, CodingKey {
        case ok, ts, active, recent
        case reviewReady = "review_ready"
        case deliverablesByPage = "deliverables_by_page"
        case agentSignals = "agent_signals"
        case macbookActions = "macbook_actions"
    }
}

private struct V2PendingReviewClear: Codable, Equatable, Sendable {
    let pageID: String
    let reason: String
    let discardReason: String?
    let clearedAt: Date
}

private struct V2LossyAny: Decodable {}

private func decodeLossyArray<T: Decodable>(_ container: KeyedDecodingContainer<V2LivePersistedState.CodingKeys>, forKey key: V2LivePersistedState.CodingKeys) -> [T] {
    guard var arr = try? container.nestedUnkeyedContainer(forKey: key) else { return [] }
    var out: [T] = []
    while !arr.isAtEnd {
        if let item = try? arr.decode(T.self) {
            out.append(item)
        } else {
            _ = try? arr.decode(V2LossyAny.self)
        }
    }
    return out
}

private struct V2LivePersistedState: Codable {
    let version: Int
    let savedAt: Date
    let active: [V2LiveAgentSession]
    let recent: [V2LiveAgentSession]
    let reviewReady: [V2AgentReviewItem]
    let deliverablesByPage: [String: [V2DeliverableItem]]
    let locallyPinnedReview: [String: V2AgentReviewItem]
    let pendingClears: [String: V2PendingReviewClear]
    let agentSignals: [String: V2AgentCardSignal]

    enum CodingKeys: String, CodingKey {
        case version, savedAt, active, recent, reviewReady, deliverablesByPage, locallyPinnedReview, pendingClears, agentSignals
    }

    init(
        version: Int,
        savedAt: Date,
        active: [V2LiveAgentSession],
        recent: [V2LiveAgentSession],
        reviewReady: [V2AgentReviewItem],
        deliverablesByPage: [String: [V2DeliverableItem]],
        locallyPinnedReview: [String: V2AgentReviewItem],
        pendingClears: [String: V2PendingReviewClear],
        agentSignals: [String: V2AgentCardSignal] = [:]
    ) {
        self.version = version
        self.savedAt = savedAt
        self.active = active
        self.recent = recent
        self.reviewReady = reviewReady
        self.deliverablesByPage = deliverablesByPage
        self.locallyPinnedReview = locallyPinnedReview
        self.pendingClears = pendingClears
        self.agentSignals = agentSignals
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        self.savedAt = (try? c.decode(Date.self, forKey: .savedAt)) ?? Date()
        self.active = decodeLossyArray(c, forKey: .active)
        self.recent = decodeLossyArray(c, forKey: .recent)
        self.reviewReady = decodeLossyArray(c, forKey: .reviewReady)
        self.deliverablesByPage = (try? c.decode([String: [V2DeliverableItem]].self, forKey: .deliverablesByPage)) ?? [:]
        self.locallyPinnedReview = (try? c.decode([String: V2AgentReviewItem].self, forKey: .locallyPinnedReview)) ?? [:]
        self.pendingClears = (try? c.decode([String: V2PendingReviewClear].self, forKey: .pendingClears)) ?? [:]
        self.agentSignals = (try? c.decode([String: V2AgentCardSignal].self, forKey: .agentSignals)) ?? [:]
    }
}

/// Fast (<5s) live bridge to Brain host's 24/7 `.taskboard` session & review state.
/// Persists its full state atomically to `~/Library/Application Support/TaskOS/taskboard-v2-live-state.json`
/// and loads synchronously on init so closing & reopening TaskBoard (even while offline or while Brain host
/// sleeps) ALWAYS preserves every card in `Agent review`, every deliverable preview, and every status.
@MainActor
@Observable
final class V2LiveSessionsStore {
    static let shared = V2LiveSessionsStore()

    private(set) var activeByPageID: [String: V2LiveAgentSession] = [:]
    private(set) var recentByPageID: [String: V2LiveAgentSession] = [:]
    private(set) var reviewByPageID: [String: V2AgentReviewItem] = [:]
    private(set) var deliverablesByPageID: [String: [V2DeliverableItem]] = [:]
    private(set) var agentSignalsByPageID: [String: V2AgentCardSignal] = [:]
    private(set) var brainReachable: Bool = true
    private(set) var lastLatencyMs: Int? = nil
    private(set) var lastRoute: String = "brainhost"
    private(set) var lastErrorDetail: String? = nil
    private(set) var lastPollAt: Date? = nil
    private(set) var lastSavedAt: Date? = nil
    private(set) var liveVersion: Int = 0

    var onSessionFinished: (@MainActor (String) -> Void)?
    var onReachabilityChanged: (@MainActor (Bool, Int?, String) -> Void)?
    var onLiveStateChanged: (@MainActor () -> Void)?
    var onMacBookActionCompleted: (@MainActor (String) -> Void)?

    private let persistenceURL: URL
    private var pollTask: Task<Void, Never>?
    private var pollingInFlight = false
    private var consecutiveTransportFailures: Int = 0
    private var wakeObserver: NSObjectProtocol?
    private var pathMonitor: NWPathMonitor?
    private var lastPathSatisfied: Bool = true
    private var locallyPinnedReview: [String: V2AgentReviewItem] = [:]
    private var pendingClears: [String: V2PendingReviewClear] = [:]
    private var processingMacBookActionIDs: Set<String> = []
    private var completedMacBookActionIDs: Set<String> = []

    nonisolated static var defaultPersistenceURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TaskOS/taskboard-v2-live-state.json")
    }

    init(persistenceURL: URL? = nil) {
        self.persistenceURL = persistenceURL ?? Self.defaultPersistenceURL
        loadStateFromDisk()
    }

    private func loadStateFromDisk() {
        guard FileManager.default.fileExists(atPath: persistenceURL.path),
              let data = try? Data(contentsOf: persistenceURL) else {
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let saved = try? dec.decode(V2LivePersistedState.self, from: data) else {
            return
        }
        var nextActive: [String: V2LiveAgentSession] = [:]
        for s in saved.active {
            if let k = Self.norm(s.pageID) { nextActive[k] = s }
        }
        var nextRecent: [String: V2LiveAgentSession] = [:]
        for s in saved.recent {
            if let k = Self.norm(s.pageID), nextRecent[k] == nil { nextRecent[k] = s }
        }
        var nextPinned: [String: V2AgentReviewItem] = [:]
        for (k, v) in saved.locallyPinnedReview {
            if let nk = Self.norm(k) { nextPinned[nk] = v }
        }
        var nextClears: [String: V2PendingReviewClear] = [:]
        for (k, v) in saved.pendingClears {
            if let nk = Self.norm(k) { nextClears[nk] = v }
        }
        var nextReview: [String: V2AgentReviewItem] = [:]
        for item in saved.reviewReady {
            if let k = Self.norm(item.pageID), nextClears[k] == nil {
                nextReview[k] = item
            }
        }
        for (k, item) in nextPinned where nextClears[k] == nil {
            if nextReview[k] == nil {
                nextReview[k] = item
            }
        }
        var nextDeliv: [String: [V2DeliverableItem]] = [:]
        for (rawK, list) in saved.deliverablesByPage {
            if let k = Self.norm(rawK) {
                let filtered = list.filter { Self.isRelevantDeliverable($0) }
                if !filtered.isEmpty {
                    nextDeliv[k] = filtered
                }
            }
        }
        var nextSignals: [String: V2AgentCardSignal] = [:]
        for (rawK, sig) in saved.agentSignals {
            if let k = Self.norm(rawK) { nextSignals[k] = sig }
        }
        activeByPageID = nextActive
        recentByPageID = nextRecent
        locallyPinnedReview = nextPinned
        pendingClears = nextClears
        reviewByPageID = nextReview
        deliverablesByPageID = nextDeliv
        agentSignalsByPageID = nextSignals
        lastSavedAt = saved.savedAt
    }

    private static let diskSaveQueue = DispatchQueue(label: "dev.taskboard.app.live-state-save", qos: .utility)

    private func saveStateToDisk(sync: Bool = false) {
        let now = Date()
        lastSavedAt = now
        let snapshot = V2LivePersistedState(
            version: 1,
            savedAt: now,
            active: Array(activeByPageID.values),
            recent: Array(recentByPageID.values),
            reviewReady: Array(reviewByPageID.values),
            deliverablesByPage: deliverablesByPageID,
            locallyPinnedReview: locallyPinnedReview,
            pendingClears: pendingClears,
            agentSignals: agentSignalsByPageID
        )
        let targetURL = persistenceURL
        let writeWork: @Sendable () -> Void = {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(snapshot) else { return }
            try? data.write(to: targetURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        }
        if sync {
            Self.diskSaveQueue.sync(execute: writeWork)
        } else {
            Self.diskSaveQueue.async(execute: writeWork)
        }
    }

    func flushPendingDiskSaves() {
        Self.diskSaveQueue.sync {}
    }

    func startPolling() {
        installConnectivityObservers()
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                let (hasActive, appVisible, isReachable) = await MainActor.run {
                    let active = !(self?.activeByPageID.isEmpty ?? true)
                    let visible = NSApp.isActive && !NSApp.isHidden
                    let reachable = self?.brainReachable ?? true
                    return (active, visible, reachable)
                }
                let delay: Double
                if !isReachable {
                    // Fast recovery polling whenever offline so reconnection appears within seconds
                    delay = 10.0
                } else if appVisible {
                    delay = hasActive ? 8.0 : 25.0
                } else {
                    delay = hasActive ? 45.0 : 90.0
                }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func installConnectivityObservers() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task.detached(priority: .utility) {
                    BrainTransport.evictStaleControlSockets()
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    self?.triggerImmediatePoll()
                }
            }
        }
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let satisfied = path.status == .satisfied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let recovered = satisfied && (!self.lastPathSatisfied || !self.brainReachable)
                    self.lastPathSatisfied = satisfied
                    if recovered {
                        Task.detached(priority: .utility) {
                            BrainTransport.evictStaleControlSockets()
                        }
                        self.triggerImmediatePoll()
                    }
                }
            }
            monitor.start(queue: DispatchQueue(label: "dev.taskboard.app.netpath", qos: .utility))
            pathMonitor = monitor
        }
    }

    func triggerImmediatePoll() {
        Task { [weak self] in
            await self?.pollOnce()
        }
    }

    /// Flushes any dead SSH ControlMaster sockets, probes Brain host across all failover routes,
    /// and triggers an immediate live state refresh + watchdog heal if needed.
    @discardableResult
    func healAndProbeNow() async -> BrainHealthReport {
        let report = await Task.detached(priority: .userInitiated) {
            BrainTransport.probeHealth(flushSocketsFirst: true)
        }.value
        if report.reachable {
            consecutiveTransportFailures = 0
            lastLatencyMs = report.latencyMs
            lastRoute = report.routeUsed
            lastErrorDetail = nil
            let flipped = !brainReachable
            brainReachable = true
            if flipped {
                liveVersion += 1
                onReachabilityChanged?(true, report.latencyMs, report.routeUsed)
            }
            await pollOnce()
        } else {
            lastErrorDetail = report.detail
            if brainReachable {
                brainReachable = false
                liveVersion += 1
                onReachabilityChanged?(false, nil, report.routeUsed)
            }
        }
        return report
    }

    func activeSession(forPageID pageID: String?) -> V2LiveAgentSession? {
        guard let key = Self.norm(pageID) else { return nil }
        return activeByPageID[key]
    }

    func recentSession(forPageID pageID: String?) -> V2LiveAgentSession? {
        guard let key = Self.norm(pageID) else { return nil }
        return recentByPageID[key]
    }

    func reviewItem(forPageID pageID: String?) -> V2AgentReviewItem? {
        guard let key = Self.norm(pageID) else { return nil }
        return reviewByPageID[key]
    }

    func deliverables(forPageID pageID: String?) -> [V2DeliverableItem] {
        guard let key = Self.norm(pageID) else { return [] }
        return deliverablesByPageID[key] ?? []
    }

    /// Rejects stray/scraped third-party HTML pages and node_modules/build fixture files
    /// so cards only ever display genuine local apps, HTML deliverables, and reports intentionally built for that task.
    nonisolated static func isRelevantDeliverable(_ item: V2DeliverableItem) -> Bool {
        if item.isLocalApp {
            return item.effectiveLocalhostURL != nil
        }
        let rel = item.relPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let blockedSubpaths = [
            "node_modules/", "/node_modules/", ".next/", "/.next/",
            "e2e/fixtures/", "/e2e/fixtures/", ".local-verification/", "/.local-verification/",
            "npm-cache/", "/npm-cache/", "test-results/", "/test-results/",
            "playwright-report/", "/playwright-report/", ".local-run/", "/.local-run/",
            "src-review/", "src-deliverables/", "source-v41/", "reference/", "/reference/", "pkg/"
        ]
        if blockedSubpaths.contains(where: { rel.contains($0) }) || rel.hasPrefix("src-") || rel.hasPrefix("source-") {
            return false
        }
        guard item.isHTMLPreview else { return true }
        let name = (rel as NSString).lastPathComponent
        let allowedDirPrefixes = [
            "preview/", "deliverables/", "deck/", "slides/", "site/",
            "pages/", "mockup/", "output/", "artifacts/"
        ]
        let allowedRootNames: Set<String> = [
            "index.html", "preview.html", "deck.html", "proposal.html",
            "comparison.html", "report.html", "audit.html", "plan.html",
            "brief.html", "landing.html", "dashboard.html", "overview.html"
        ]
        let inAllowedDir = allowedDirPrefixes.contains(where: { rel.hasPrefix($0) })
        if !inAllowedDir && !allowedRootNames.contains(name) {
            return false
        }
        // If cached locally, also verify it is a safe non-symlink regular file and not a scraped website dump
        guard isSafeRelativePath(item.sid),
              !item.sid.contains("/"),
              isSafeRelativePath(item.relPath) else {
            return false
        }
        let cacheRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/TaskBoard/deliverables")
        let localURL = cacheRoot
            .appendingPathComponent(item.sid)
            .appendingPathComponent(item.relPath)
        if isRegularNonSymlinkFile(localURL, containedIn: cacheRoot),
           let fh = try? FileHandle(forReadingFrom: localURL) {
            defer { try? fh.close() }
            if let headData = try? fh.read(upToCount: 4096),
               let head = String(data: headData, encoding: .utf8)?.lowercased() {
                let scrapeMarkers = ["/_next/static/", "data-dpl-id=", "__next_data__", "/wp-content/", "cdn-cgi/"]
                if scrapeMarkers.contains(where: { head.contains($0) }) {
                    return false
                }
            }
        }
        return true
    }

    nonisolated static func isRegularNonSymlinkFile(_ url: URL, containedIn root: URL?) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
              values.isSymbolicLink == false,
              values.isRegularFile == true else {
            return false
        }
        if let root {
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
            let resolvedFile = url.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
            guard resolvedFile.hasPrefix(prefix) else { return false }
        }
        return true
    }

    /// Ensures a local product app preview is running (auto-restarting on Brain host if stopped),
    /// transparently forwards Brain host's port onto MacBook `localhost:<port>`, and opens it in the browser.
    func openLocalhostPreview(_ item: V2DeliverableItem) async throws -> URL {
        guard let port = item.effectivePort,
              let urlStr = item.effectiveLocalhostURL,
              let targetURL = URL(string: urlStr) else {
            throw NSError(domain: "TaskBoardV2.Localhost", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid localhost preview URL"])
        }

        let route = item.effectiveRoute
        let repo = item.repo ?? ""
        let worktree = item.worktree ?? ""
        let hostIsLocal = Self.isLocalPrimaryBrainHost()

        try await Task.detached(priority: .userInitiated) {
            // 1. Ensure the dev server is running on the host where the repo lives
            var ensureArgs = ["preview", "ensure", "--port", "\(port)", "--route", route]
            if !repo.isEmpty { ensureArgs.append(contentsOf: ["--repo", repo]) }
            if !worktree.isEmpty { ensureArgs.append(contentsOf: ["--worktree", worktree]) }

            if hostIsLocal {
                if !BrainTransport.isLocalPortListening(port) {
                    let res = Self.runBrainToolsCommandResult(args: ensureArgs, timeoutSeconds: 32)
                    if !res.ok && !BrainTransport.isLocalPortListening(port) {
                        throw NSError(domain: "TaskBoardV2.Localhost", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not start local server on port \(port)"])
                    }
                }
            } else {
                // Ensure Brain host server is up (fast <300ms when already live; auto-restarts if stopped)
                let ensureRes = Self.runBrainToolsCommandResult(args: ensureArgs, timeoutSeconds: 32)
                if ensureRes.isTransportFailure {
                    throw NSError(domain: "TaskBoardV2.Localhost", code: 3, userInfo: [NSLocalizedDescriptionKey: "Brain host unreachable while checking localhost:\(port)"])
                }
                // Establish smooth MacBook localhost:<port> -> Brain host 127.0.0.1:<port> tunnel
                let fwd = BrainTransport.ensureLocalPortForward(localPort: port, remotePort: port, timeoutSeconds: 8)
                if !fwd.ok {
                    throw NSError(domain: "TaskBoardV2.Localhost", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not forward localhost:\(port) from Brain host (\(fwd.detail))"])
                }
            }
        }.value

        NSWorkspace.shared.open(targetURL)
        return targetURL
    }

    private nonisolated static func runBrainToolsCommandResult(args: [String], timeoutSeconds: Double) -> BrainExecResult {
        BrainTransport.runBrainBin("taskboard-tools", args: args, stdinData: nil, timeoutSeconds: timeoutSeconds)
    }

    /// Syncs a deliverable (or its full preview/ bundle folder with CSS & assets) from Brain host to local cache
    /// and returns the local file URL ready to open in Safari/Chrome or Finder.
    func fetchDeliverableToLocalCache(_ item: V2DeliverableItem) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try Self.syncDeliverableFile(item)
        }.value
    }

    func openDeliverable(_ item: V2DeliverableItem, revealInFinder: Bool = false) async throws -> URL {
        let localURL = try await fetchDeliverableToLocalCache(item)
        if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([localURL])
        } else {
            NSWorkspace.shared.open(localURL)
        }
        return localURL
    }

    /// Syncs a deliverable from Brain host directly into Your MacBook `~/Downloads/` folder
    /// (with size-scaled timeout for large videos/zips) and optionally opens or reveals it in Finder.
    func saveDeliverableToDownloads(
        _ item: V2DeliverableItem,
        openAfter: Bool = false,
        revealInFinder: Bool = true
    ) async throws -> URL {
        let cachedURL = try await fetchDeliverableToLocalCache(item)
        let destURL = try await Task.detached(priority: .userInitiated) {
            try Self.copyToMacBookDownloads(sourceURL: cachedURL, preferredName: item.shortName)
        }.value
        if openAfter {
            NSWorkspace.shared.open(destURL)
        } else if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([destURL])
        }
        onMacBookActionCompleted?("Saved \(destURL.lastPathComponent) to Downloads")
        return destURL
    }

    nonisolated static func copyToMacBookDownloads(sourceURL: URL, preferredName: String, destinationDir: URL? = nil) throws -> URL {
        guard isRegularNonSymlinkFile(sourceURL, containedIn: nil) else {
            throw NSError(domain: "TaskBoardV2.Downloads", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refused to copy non-regular or symlink file."])
        }
        let fm = FileManager.default
        let downloadsDir = destinationDir
            ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        try fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let safeName = sanitizeDownloadFilename(preferredName)
        var destURL = downloadsDir.appendingPathComponent(safeName)
        if sourceURL.standardizedFileURL == destURL.standardizedFileURL {
            return destURL
        }
        if fm.fileExists(atPath: destURL.path) {
            let ext = (safeName as NSString).pathExtension
            let stem = (safeName as NSString).deletingPathExtension
            var suffix = 2
            while fm.fileExists(atPath: destURL.path) && suffix < 10_000 {
                let candidate = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                destURL = downloadsDir.appendingPathComponent(candidate)
                suffix += 1
            }
        }
        try fm.copyItem(at: sourceURL, to: destURL)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destURL.path)
        return destURL
    }

    nonisolated static func sanitizeDownloadFilename(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._ -")
        let cleaned = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return cleaned.isEmpty ? "deliverable.bin" : String(cleaned.prefix(180))
    }

    nonisolated static func isSafeMacBookRemotePath(_ rawPath: String) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(".."), !trimmed.contains("\0") else { return false }
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let brainPath = BrainConfig.current.brainHome.path
        let allowedPrefixes = [
            "~/.taskboard/sessions/",
            "\(brainPath)/sessions/",
            "\(homePath)/Downloads/",
            "\(homePath)/Desktop/",
            "\(homePath)/Documents/",
            "\(homePath)/dev/",
            "\(homePath)/.taskboard/sessions/",
            "/Users/alex/Downloads/",
            "/Users/alex/Desktop/",
            "/Users/alex/Documents/",
            "/Users/alex/dev/",
            "/Users/alex/.taskboard/sessions/"
        ]
        guard allowedPrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return false }
        let low = trimmed.lowercased()
        let blockedSecretParts = ["/.ssh/", "/.aws/", "/secrets/", "/.env", ".pem", ".key", "notion_token", "credentials"]
        if blockedSecretParts.contains(where: { low.contains($0) }) { return false }
        // Disallow whitespace to prevent remote rsync argument splitting
        let allowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-")
        return trimmed.unicodeScalars.allSatisfy { allowedChars.contains($0) }
    }

    private func processPendingMacBookActions(_ actions: [V2MacBookAction]) {
        guard !actions.isEmpty else { return }
        for action in actions {
            guard !processingMacBookActionIDs.contains(action.id),
                  !completedMacBookActionIDs.contains(action.id) else {
                continue
            }
            processingMacBookActionIDs.insert(action.id)
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.processingMacBookActionIDs.remove(action.id) }
                await self.executeMacBookAction(action)
            }
        }
    }

    private func executeMacBookAction(_ action: V2MacBookAction) async {
        switch action.kind {
        case "download_file":
            guard let remotePath = action.remotePath, Self.isSafeMacBookRemotePath(remotePath) else {
                completedMacBookActionIDs.insert(action.id)
                _ = await Task.detached(priority: .utility) {
                    Self.runBrainToolsCommandResult(args: ["macbook", "ack", action.id, "--status", "failed", "--error", "invalid remote path"], timeoutSeconds: 10)
                }.value
                return
            }
            let preferredName = Self.sanitizeDownloadFilename(action.filename ?? URL(fileURLWithPath: remotePath).lastPathComponent)
            let estBytes = max(1, action.bytes ?? 10_000_000)
            let timeout = max(35.0, min(300.0, Double(estBytes) / 250_000.0 + 35.0))
            let pullResult: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let downloadsDir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
                do {
                    try fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
                    let destURL = downloadsDir.appendingPathComponent(preferredName)
                    if Self.isLocalPrimaryBrainHost() {
                        let srcURL = URL(fileURLWithPath: remotePath)
                        let resolvedPath = srcURL.resolvingSymlinksInPath().path
                        guard Self.isSafeMacBookRemotePath(resolvedPath),
                              Self.isRegularNonSymlinkFile(srcURL, containedIn: nil) else {
                            return .failure(NSError(domain: "TaskBoardV2.MacBookDrop", code: 3, userInfo: [NSLocalizedDescriptionKey: "Refused unsafe local file path"]))
                        }
                        let copied = try Self.copyToMacBookDownloads(sourceURL: srcURL, preferredName: preferredName)
                        return .success(copied)
                    }
                    let stageDir = fm.temporaryDirectory.appendingPathComponent("taskboard-mb-drop-\(UUID().uuidString)", isDirectory: true)
                    try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    defer { try? fm.removeItem(at: stageDir) }
                    let res = BrainTransport.rsyncFromRemote(
                        remotePath: remotePath,
                        localDestinationDir: stageDir.path + "/",
                        timeoutSeconds: timeout
                    )
                    guard res.ok else {
                        let msg = res.timedOut ? "rsync timed out pulling \(preferredName)" : "rsync failed: \(res.stderrText.prefix(120))"
                        return .failure(NSError(domain: "TaskBoardV2.MacBookDrop", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]))
                    }
                    let remoteBase = URL(fileURLWithPath: remotePath).lastPathComponent
                    let stagedFile = stageDir.appendingPathComponent(remoteBase)
                    guard Self.isRegularNonSymlinkFile(stagedFile, containedIn: stageDir) else {
                        return .failure(NSError(domain: "TaskBoardV2.MacBookDrop", code: 2, userInfo: [NSLocalizedDescriptionKey: "Transferred file missing or invalid in staging folder"]))
                    }
                    let finalURL = try Self.copyToMacBookDownloads(sourceURL: stagedFile, preferredName: preferredName)
                    _ = destURL
                    return .success(finalURL)
                } catch {
                    return .failure(error)
                }
            }.value

            switch pullResult {
            case let .success(localURL):
                completedMacBookActionIDs.insert(action.id)
                // Security: never auto-launch/execute remote-queued files from the background poller;
                // always reveal safely in Finder instead.
                if action.openAfter == true || action.reveal == true {
                    NSWorkspace.shared.activateFileViewerSelecting([localURL])
                }
                onMacBookActionCompleted?("Saved \(localURL.lastPathComponent) to Downloads")
                _ = await Task.detached(priority: .utility) {
                    Self.runBrainToolsCommandResult(args: ["macbook", "ack", action.id, "--status", "done", "--dest", localURL.path], timeoutSeconds: 10)
                }.value
            case let .failure(err):
                // Do NOT mark completed on transient failure unless acked; allow next poll to retry cleanly.
                onMacBookActionCompleted?("Transfer retrying: \(err.localizedDescription)")
            }

        case "copy_text":
            let text = action.text ?? ""
            guard !text.isEmpty else {
                completedMacBookActionIDs.insert(action.id)
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            completedMacBookActionIDs.insert(action.id)
            let lbl = (action.label?.isEmpty == false) ? action.label! : "Copied to clipboard"
            onMacBookActionCompleted?("Copied to clipboard: \(lbl)")
            _ = await Task.detached(priority: .utility) {
                Self.runBrainToolsCommandResult(args: ["macbook", "ack", action.id, "--status", "done"], timeoutSeconds: 10)
            }.value

        case "open_url":
            guard let raw = action.url,
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                completedMacBookActionIDs.insert(action.id)
                return
            }
            completedMacBookActionIDs.insert(action.id)
            NSWorkspace.shared.open(url)
            onMacBookActionCompleted?("Opened \(action.label ?? url.host ?? "link")")
            _ = await Task.detached(priority: .utility) {
                Self.runBrainToolsCommandResult(args: ["macbook", "ack", action.id, "--status", "done"], timeoutSeconds: 10)
            }.value

        default:
            completedMacBookActionIDs.insert(action.id)
        }
    }

    func readDeliverableText(_ item: V2DeliverableItem) async -> String? {
        guard let url = try? await fetchDeliverableToLocalCache(item) else {
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            guard Self.isRegularNonSymlinkFile(url, containedIn: nil),
                  let data = try? Data(contentsOf: url) else {
                return nil
            }
            let clipped = data.count > 260_000 ? data.prefix(260_000) : data[...]
            return String(decoding: clipped, as: UTF8.self)
        }.value
    }

    /// Pins a card into the Agent review column locally (e.g. manual drag) and persists to disk asynchronously
    /// so closing & reopening TaskBoard or Notion syncs never drop it out of Agent review.
    func pinReview(pageID: String?, title: String, agent: String = "Chief of Staff") {
        guard let key = Self.norm(pageID) else { return }
        pendingClears.removeValue(forKey: key)
        let existing = reviewByPageID[key] ?? locallyPinnedReview[key]
        let item = existing ?? V2AgentReviewItem(
            pageID: key,
            title: title,
            agent: agent,
            pillar: "task",
            proactive: false,
            hasDraft: false,
            engineDisplay: "",
            summaryPoints: [],
            url: "",
            sid: "",
            completedAt: ISO8601DateFormatter().string(from: Date()),
            completedTs: Date().timeIntervalSince1970
        )
        locallyPinnedReview[key] = item
        reviewByPageID[key] = item
        liveVersion += 1
        saveStateToDisk(sync: false)
    }

    /// Optimistically clear an item from the Agent review column, persist to disk asynchronously,
    /// and sync removal to Brain host (automatically retrying when Brain host reconnects if offline).
    func clearReview(pageID: String?, reason: String = "reviewed", discardReason: String? = nil) {
        guard let key = Self.norm(pageID) else { return }
        let removed = reviewByPageID.removeValue(forKey: key)
        let removedPin = locallyPinnedReview.removeValue(forKey: key)
        let pending = V2PendingReviewClear(
            pageID: key,
            reason: reason,
            discardReason: discardReason,
            clearedAt: Date()
        )
        pendingClears[key] = pending
        if removed != nil || removedPin != nil {
            liveVersion += 1
        }
        saveStateToDisk(sync: false)
        Task { @MainActor [weak self] in
            let ok = await Task.detached(priority: .utility) {
                var args = ["autopilot", "review-clear", "--page-id", key, "--reason", reason]
                if let discardReason, !discardReason.isEmpty {
                    args.append(contentsOf: ["--discard-reason", discardReason])
                }
                return Self.runBrainCommand(args: args, timeoutSeconds: 8) != nil
            }.value
            if ok, let self, self.pendingClears[key]?.clearedAt == pending.clearedAt {
                self.pendingClears.removeValue(forKey: key)
                self.saveStateToDisk()
            }
        }
    }

    func pollOnce() async {
        guard !pollingInFlight else { return }
        pollingInFlight = true
        defer { pollingInFlight = false }

        let outcome = await Task.detached(priority: .utility) {
            Self.fetchSnapshotWithDiagnostics()
        }.value

        lastPollAt = Date()
        let payload: V2LiveSnapshotPayload
        let filteredDeliverables: [String: [V2DeliverableItem]]
        switch outcome {
        case .ok(let p, let prefilteredDeliv, let route, let latencyMs):
            consecutiveTransportFailures = 0
            lastLatencyMs = latencyMs
            lastRoute = route
            lastErrorDetail = nil
            payload = p
            filteredDeliverables = prefilteredDeliv
        case .decodeFailed(let route, let latencyMs, let detail):
            // SSH connected cleanly to Brain host; do NOT falsely report "Brain host offline"!
            consecutiveTransportFailures = 0
            lastLatencyMs = latencyMs
            lastRoute = route
            lastErrorDetail = detail
            if !brainReachable {
                brainReachable = true
                liveVersion += 1
                onReachabilityChanged?(true, latencyMs, route)
            }
            return
        case .transportFailed(let detail, let route):
            consecutiveTransportFailures += 1
            lastErrorDetail = detail
            // Require 2 consecutive transport failures (each already retried direct across failover routes)
            // before showing "Brain host offline" so a single transient network blip never flickers the UI.
            if brainReachable && consecutiveTransportFailures >= 2 {
                brainReachable = false
                liveVersion += 1
                onReachabilityChanged?(false, nil, route)
            }
            return
        }

        // Flush any clears that happened while Brain host was offline before applying remote state
        if !pendingClears.isEmpty {
            let toFlush = Array(pendingClears.values)
            var flushedKeys: [String] = []
            for clear in toFlush {
                let ok = await Task.detached(priority: .utility) {
                    var args = ["autopilot", "review-clear", "--page-id", clear.pageID, "--reason", clear.reason]
                    if let dr = clear.discardReason, !dr.isEmpty {
                        args.append(contentsOf: ["--discard-reason", dr])
                    }
                    return Self.runBrainCommand(args: args, timeoutSeconds: 8) != nil
                }.value
                if ok {
                    flushedKeys.append(clear.pageID)
                }
            }
            let now = Date()
            for key in flushedKeys {
                // Keep suppression brief (30s) if Brain host snapshot came from right before flush
                if let existing = pendingClears[key], now.timeIntervalSince(existing.clearedAt) > 30 {
                    pendingClears.removeValue(forKey: key)
                }
            }
        }

        let previouslyActive = Set(activeByPageID.keys)
        var nextActive: [String: V2LiveAgentSession] = [:]
        for sess in payload.active ?? [] {
            if let key = Self.norm(sess.pageID) {
                nextActive[key] = sess
            }
        }
        var nextRecent: [String: V2LiveAgentSession] = [:]
        for sess in payload.recent ?? [] {
            if let key = Self.norm(sess.pageID), nextRecent[key] == nil {
                nextRecent[key] = sess
            }
        }

        let previousClears = pendingClears
        let remoteReviewIDs = Set((payload.reviewReady ?? []).compactMap { Self.norm($0.pageID) })
        let now = Date()
        pendingClears = pendingClears.filter { key, clear in
            remoteReviewIDs.contains(key) || now.timeIntervalSince(clear.clearedAt) < 120
        }
        let clearsChanged = pendingClears != previousClears

        var nextReview: [String: V2AgentReviewItem] = [:]
        for item in payload.reviewReady ?? [] {
            if let key = Self.norm(item.pageID), pendingClears[key] == nil {
                nextReview[key] = item
                // Upgrade local pin with richer remote item if present
                if locallyPinnedReview[key] != nil {
                    locallyPinnedReview[key] = item
                }
            }
        }
        // Preserve any cards Alex explicitly pinned to Agent review locally (unless actively running or cleared)
        for (key, pinned) in locallyPinnedReview {
            if pendingClears[key] == nil && nextActive[key] == nil && nextReview[key] == nil {
                nextReview[key] = pinned
            }
        }

        let nextDeliverables = filteredDeliverables

        var nextSignals: [String: V2AgentCardSignal] = [:]
        for (rawKey, sig) in payload.agentSignals ?? [:] {
            if let key = Self.norm(rawKey) {
                nextSignals[key] = sig
            }
        }

        let wasReachable = brainReachable
        let changed = !brainReachable
            || nextActive != activeByPageID
            || nextReview != reviewByPageID
            || nextRecent != recentByPageID
            || nextDeliverables != deliverablesByPageID
            || nextSignals != agentSignalsByPageID

        brainReachable = true
        if changed {
            activeByPageID = nextActive
            recentByPageID = nextRecent
            reviewByPageID = nextReview
            deliverablesByPageID = nextDeliverables
            agentSignalsByPageID = nextSignals
            liveVersion += 1
        }
        if changed || clearsChanged || lastSavedAt == nil {
            saveStateToDisk(sync: false)
        }

        if !wasReachable {
            onReachabilityChanged?(true, lastLatencyMs, lastRoute)
        }
        if changed || !wasReachable {
            onLiveStateChanged?()
        }

        // Immediately trigger single-page Notion pull for any session that just finished!
        let finishedIDs = previouslyActive.subtracting(Set(nextActive.keys))
        for pid in finishedIDs {
            onSessionFinished?(pid)
        }

        // Automatically execute any queued MacBook file deliveries, clipboard copies, or URL opens from Brain host agents!
        if let pendingActions = payload.macbookActions, !pendingActions.isEmpty {
            processPendingMacBookActions(pendingActions)
        }
    }

    nonisolated static func retrySessionOnBrainHost(pageID: String) -> (ok: Bool, message: String) {
        let trimmed = pageID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet(charactersIn: "0123456789abcdef-")
        guard !trimmed.isEmpty,
              trimmed.count <= 40,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return (false, "Invalid task ID for retry")
        }
        let res = runBrainCommandResult(args: ["sessions", "retry", trimmed], timeoutSeconds: 18)
        if res.isTransportFailure {
            return (false, "Brain host unreachable while retrying")
        }
        guard res.exitCode == 0 else {
            return (false, "Retry failed (exit \(res.exitCode))")
        }
        if let json = try? JSONSerialization.jsonObject(with: res.stdout) as? [String: Any] {
            let ok = (json["ok"] as? Bool) ?? false
            if ok {
                let engine = (json["engine"] as? String) ?? "agent"
                let status = (json["status"] as? String) ?? "queued"
                if (json["already_active"] as? Bool) == true {
                    return (true, "Already \(status) on Brain host (\(engine))")
                }
                return (true, "Re-dispatched on Brain host (\(engine), \(status))")
            }
            let err = (json["error"] as? String) ?? "Couldn't restart session"
            return (false, err)
        }
        return (true, "Retry requested on Brain host")
    }

    // MARK: - Transport (Local primary Brain host OR Self-Healing Multi-Route SSH from MacBook)

    nonisolated static func isLocalPrimaryBrainHost() -> Bool {
        BrainTransport.isLocalPrimaryBrainHost()
    }

    private enum SnapshotFetchOutcome: Sendable {
        case ok(V2LiveSnapshotPayload, [String: [V2DeliverableItem]], route: String, latencyMs: Int)
        case decodeFailed(route: String, latencyMs: Int, detail: String)
        case transportFailed(detail: String, route: String)
    }

    private nonisolated static func filterDeliverablesOffMain(_ raw: [String: [V2DeliverableItem]]?) -> [String: [V2DeliverableItem]] {
        var out: [String: [V2DeliverableItem]] = [:]
        for (rawKey, list) in raw ?? [:] {
            if let key = norm(rawKey) {
                let filtered = list.filter { isRelevantDeliverable($0) }
                if !filtered.isEmpty {
                    out[key] = filtered
                }
            }
        }
        return out
    }

    private nonisolated static func fetchSnapshotWithDiagnostics() -> SnapshotFetchOutcome {
        let res = runBrainCommandResult(args: ["sessions", "live", "--json"], timeoutSeconds: 12)
        if res.isTransportFailure {
            let reason = res.launchError ?? (res.timedOut ? "SSH timed out" : (res.stderrText.isEmpty ? "SSH exit \(res.exitCode)" : String(res.stderrText.prefix(120))))
            return .transportFailed(detail: reason, route: res.routeUsed)
        }
        guard res.exitCode == 0 else {
            return .decodeFailed(route: res.routeUsed, latencyMs: res.latencyMs, detail: "Remote brain exited \(res.exitCode)")
        }
        if let decoded = try? JSONDecoder().decode(V2LiveSnapshotPayload.self, from: res.stdout) {
            let deliv = filterDeliverablesOffMain(decoded.deliverablesByPage)
            return .ok(decoded, deliv, route: res.routeUsed, latencyMs: res.latencyMs)
        }
        // Tolerate any leading log line before JSON payload
        if let raw = String(data: res.stdout, encoding: .utf8),
           let start = raw.firstIndex(of: "{"),
           let end = raw.lastIndex(of: "}"),
           start <= end,
           let slice = String(raw[start...end]).data(using: .utf8),
           let decoded = try? JSONDecoder().decode(V2LiveSnapshotPayload.self, from: slice) {
            let deliv = filterDeliverablesOffMain(decoded.deliverablesByPage)
            return .ok(decoded, deliv, route: res.routeUsed, latencyMs: res.latencyMs)
        }
        return .decodeFailed(route: res.routeUsed, latencyMs: res.latencyMs, detail: "Unexpected snapshot JSON format")
    }

    private nonisolated static func runBrainCommand(args: [String], timeoutSeconds: Double) -> Data? {
        let res = runBrainCommandResult(args: args, timeoutSeconds: timeoutSeconds)
        return res.ok ? res.stdout : nil
    }

    private nonisolated static func runBrainCommandResult(args: [String], timeoutSeconds: Double) -> BrainExecResult {
        BrainTransport.runBrainBin("taskboard-brain", args: args, stdinData: nil, timeoutSeconds: timeoutSeconds)
    }

    private nonisolated static func isSafeRelativePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.contains(".."), !trimmed.contains("\0") else {
            return false
        }
        // Strict character allowlist preventing remote SSH shell metacharacter injection via rsync
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    nonisolated static func syncPlan(for item: V2DeliverableItem) -> (isBundle: Bool, remotePath: String) {
        let base = BrainConfig.current.remoteBrainHome
        let useBundle = item.isHTMLPreview && isSafeRelativePath(item.bundleDir)
        if useBundle {
            return (true, "\(base)/sessions/\(item.sid)/\(item.bundleDir)/")
        }
        return (false, "\(base)/sessions/\(item.sid)/\(item.relPath)")
    }

    private nonisolated static func syncDeliverableFile(_ item: V2DeliverableItem) throws -> URL {
        let trimmedRel = item.relPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let fm = FileManager.default
        if isLocalPrimaryBrainHost() {
            // Allow direct absolute local paths for locally created deliverables when safe and regular
            if trimmedRel.hasPrefix("/") {
                let absURL = URL(fileURLWithPath: trimmedRel).standardizedFileURL
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: absURL.path, isDirectory: &isDir), !isDir.boolValue {
                    return absURL
                }
            }
            guard isSafeRelativePath(item.sid),
                  !item.sid.contains("/"),
                  isSafeRelativePath(item.relPath) else {
                throw NSError(domain: "TaskBoard.Deliverables", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid deliverable path"])
            }
            let sessionsRoot = BrainConfig.current.brainHome.appendingPathComponent("sessions")
            let localFile = sessionsRoot
                .appendingPathComponent(item.sid)
                .appendingPathComponent(item.relPath)
            guard isRegularNonSymlinkFile(localFile, containedIn: sessionsRoot) else {
                throw NSError(domain: "TaskBoard.Deliverables", code: 2, userInfo: [NSLocalizedDescriptionKey: "Deliverable file not found or invalid on disk"])
            }
            return localFile
        }
        guard isSafeRelativePath(item.sid),
              !item.sid.contains("/"),
              isSafeRelativePath(item.relPath) else {
            throw NSError(domain: "TaskBoard.Deliverables", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid deliverable path"])
        }

        let cacheRoot = (fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches"))
            .appendingPathComponent("TaskBoard/deliverables")
            .appendingPathComponent(item.sid)

        let plan = syncPlan(for: item)
        let localTargetDir: URL
        if plan.isBundle {
            localTargetDir = cacheRoot.appendingPathComponent(item.bundleDir)
            try fm.createDirectory(at: localTargetDir, withIntermediateDirectories: true)
        } else {
            let relParent = (item.relPath as NSString).deletingLastPathComponent
            localTargetDir = relParent.isEmpty ? cacheRoot : cacheRoot.appendingPathComponent(relParent)
            try fm.createDirectory(at: localTargetDir, withIntermediateDirectories: true)
        }
        let remotePath = plan.remotePath

        let localFile = cacheRoot.appendingPathComponent(item.relPath)
        // Scale rsync timeout dynamically so large videos / zip bundles never hit a 20s cutoff on Wi-Fi.
        let rsyncTimeout = max(30.0, min(300.0, Double(max(item.bytes, 1)) / 250_000.0 + 30.0))
        let res = BrainTransport.rsyncFromRemote(
            remotePath: remotePath,
            localDestinationDir: localTargetDir.path + "/",
            timeoutSeconds: rsyncTimeout
        )
        if !res.ok {
            if isRegularNonSymlinkFile(localFile, containedIn: cacheRoot) {
                return localFile
            }
            let detail = res.timedOut ? "Timed out fetching preview from Brain host" : "Couldn't fetch preview from Brain host (\(res.stderrText.prefix(120)))"
            throw NSError(domain: "TaskBoardV2.Deliverables", code: res.timedOut ? 3 : 4, userInfo: [NSLocalizedDescriptionKey: detail])
        }

        guard isRegularNonSymlinkFile(localFile, containedIn: cacheRoot) else {
            throw NSError(domain: "TaskBoardV2.Deliverables", code: 5, userInfo: [NSLocalizedDescriptionKey: "Synced folder did not contain a safe regular file at \(item.relPath)"])
        }
        return localFile
    }

    // MARK: - Persistence Self-Test

    @MainActor
    static func selfTestPersistence() -> [String] {
        var failures: [String] = []
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("taskboard-v2-live-selftest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let pid = "11111111-2222-3333-4444-555555555506"
        let s1 = V2LiveSessionsStore(persistenceURL: tmp)
        s1.pinReview(pageID: pid, title: "Runway Media test")
        s1.flushPendingDiskSaves()
        if s1.reviewItem(forPageID: pid) == nil {
            failures.append("V2LiveSessionsStore: pinReview did not populate reviewItem")
        }

        // Simulate full app quit + cold relaunch while Brain host is completely offline!
        let s2 = V2LiveSessionsStore(persistenceURL: tmp)
        if s2.reviewItem(forPageID: pid)?.title != "Runway Media test" {
            failures.append("V2LiveSessionsStore: Agent review item lost across app close/reopen!")
        }

        // Clear review and confirm removal ALSO persists across close/reopen
        s2.clearReview(pageID: pid, reason: "done")
        s2.flushPendingDiskSaves()
        let s3 = V2LiveSessionsStore(persistenceURL: tmp)
        if s3.reviewItem(forPageID: pid) != nil {
            failures.append("V2LiveSessionsStore: clearReview did not persist across relaunch")
        }

        // Security regression: reject spaces in remote rsync paths & never overwrite existing Downloads file
        if isSafeMacBookRemotePath("/Users/alex/Downloads/a /etc/passwd") {
            failures.append("V2LiveSessionsStore: isSafeMacBookRemotePath failed to reject space-separated rsync path")
        }
        let dlTmp = FileManager.default.temporaryDirectory.appendingPathComponent("tb-dl-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dlTmp) }
        try? FileManager.default.createDirectory(at: dlTmp, withIntermediateDirectories: true)
        let srcFile = dlTmp.appendingPathComponent("src.txt")
        let existingDest = dlTmp.appendingPathComponent("report.txt")
        try? Data("new".utf8).write(to: srcFile)
        try? Data("original".utf8).write(to: existingDest)
        if let copied = try? copyToMacBookDownloads(sourceURL: srcFile, preferredName: "report.txt", destinationDir: dlTmp) {
            if copied.lastPathComponent != "report (2).txt" {
                failures.append("V2LiveSessionsStore: copyToMacBookDownloads overwrote existing file instead of deduplicating (\(copied.lastPathComponent))")
            }
            if (try? String(contentsOf: existingDest, encoding: .utf8)) != "original" {
                failures.append("V2LiveSessionsStore: existing destination file was modified during deduplicated copy")
            }
        } else {
            failures.append("V2LiveSessionsStore: copyToMacBookDownloads failed on regular file")
        }

        // Deliverable filtering: reject node_modules HTML junk and accept local_app localhost previews
        let junk = V2DeliverableItem(
            sid: "s-test",
            pageID: pid,
            relPath: "reddit-services-platform/node_modules/playwright-core/lib/vite/dashboard/index.html",
            bundleDir: "reddit-services-platform/node_modules/playwright-core/lib/vite/dashboard",
            title: "Junk",
            kind: "html_preview",
            bytes: 1024,
            updated: "2026-11-25T13:00:00Z"
        )
        if isRelevantDeliverable(junk) {
            failures.append("V2LiveSessionsStore: node_modules index.html was not rejected")
        }
        let localApp = V2DeliverableItem(
            sid: "s-test",
            pageID: pid,
            relPath: "local-preview.json",
            bundleDir: "",
            title: "PulseTrack Local Preview",
            kind: "local_app",
            bytes: 0,
            updated: "2026-11-25T13:00:00Z",
            url: "http://localhost:3027/c/e2e-fixtures/portal-search.html",
            host: "brainhost",
            port: 3027,
            route: "/c/e2e-fixtures/portal-search.html",
            repo: "pulsetrack",
            branch: "alex/agent-search-history-local",
            live: true
        )
        if !isRelevantDeliverable(localApp) || !localApp.isLocalApp || localApp.effectivePort != 3027 {
            failures.append("V2LiveSessionsStore: local_app localhost deliverable failed validation")
        }
        let htmlRealTitle = V2DeliverableItem(
            sid: "s-acmestaff",
            pageID: pid,
            relPath: "deliverables/acmestaff-news-v41-review/index.html",
            bundleDir: "deliverables/acmestaff-news-v41-review",
            title: "AcmeStaff UK and US news drafts",
            kind: "html_preview",
            bytes: 7005,
            updated: "2026-11-25T12:58:32+00:00"
        )
        if htmlRealTitle.displayLabel != "AcmeStaff UK and US news drafts" || htmlRealTitle.formattedDate == nil {
            failures.append("V2LiveSessionsStore: html_preview did not preserve title or date (\(htmlRealTitle.displayLabel))")
        }
        let htmlLegacyTitle = V2DeliverableItem(
            sid: "s-acmestaff",
            pageID: pid,
            relPath: "deliverables/acmestaff-news-v41-review/island-doctors/original.html",
            bundleDir: "deliverables/acmestaff-news-v41-review/island-doctors",
            title: "HTML Page Preview (deliverables/acmestaff-news-v41-review/island-doctors/original.html)",
            kind: "html_preview",
            bytes: 9184,
            updated: "2026-11-25T12:55:16+00:00"
        )
        if htmlLegacyTitle.displayLabel != "Island Doctors (Original)" {
            failures.append("V2LiveSessionsStore: legacy HTML wrapper title did not humanize (\(htmlLegacyTitle.displayLabel))")
        }
        let videoDeliverable = V2DeliverableItem(
            sid: "s-beacon-video",
            pageID: pid,
            relPath: "deliverables/beacon-care-insurance-costs-2026-v5-new-brand.mp4",
            bundleDir: "deliverables",
            title: "Beacon Care Insurance Costs 2026 v5 New Brand",
            kind: "video",
            bytes: 43_159_708,
            updated: "2026-11-25T21:00:00+00:00"
        )
        if !videoDeliverable.isVideo || !videoDeliverable.isDownloadableFile || !isRelevantDeliverable(videoDeliverable) {
            failures.append("V2LiveSessionsStore: video deliverable failed validation")
        }
        if !isSafeMacBookRemotePath("/Users/alex/Downloads/beacon-care-insurance-costs-2026-v5-new-brand.mp4") {
            failures.append("V2LiveSessionsStore: valid Brain host Downloads video path rejected")
        }
        if isSafeMacBookRemotePath("/Users/alex/.ssh/id_ed25519") || isSafeMacBookRemotePath("/Users/alex/Downloads/../.ssh/id_ed25519") {
            failures.append("V2LiveSessionsStore: unsafe secret/traversal path was not rejected")
        }
        let zipDeliverable = V2DeliverableItem(
            sid: "s-acmestaff-zip",
            pageID: pid,
            relPath: "deliverables/acmestaff-news-lovable-upload.zip",
            bundleDir: "deliverables",
            title: "AcmeStaff News Lovable Upload",
            kind: "archive",
            bytes: 10_159_347,
            updated: "2026-11-26T12:00:00Z"
        )
        let zipPlan = syncPlan(for: zipDeliverable)
        if !zipDeliverable.isArchive || !zipDeliverable.isDownloadableFile || !isRelevantDeliverable(zipDeliverable) || zipPlan.isBundle || !zipPlan.remotePath.hasSuffix("deliverables/acmestaff-news-lovable-upload.zip") {
            failures.append("V2LiveSessionsStore: zip deliverable validation or single-file sync plan failed")
        }
        let htmlPlan = syncPlan(for: htmlRealTitle)
        if !htmlPlan.isBundle || !htmlPlan.remotePath.hasSuffix("deliverables/acmestaff-news-v41-review/") {
            failures.append("V2LiveSessionsStore: HTML deliverable did not preserve bundle sync plan")
        }
        let stagedCopy = V2DeliverableItem(
            sid: "s-acmestaff",
            pageID: pid,
            relPath: "src-review/index.html",
            bundleDir: "src-review",
            title: "Staged Copy",
            kind: "html_preview",
            bytes: 7005,
            updated: "2026-11-25T12:58:32+00:00"
        )
        if isRelevantDeliverable(stagedCopy) {
            failures.append("V2LiveSessionsStore: staged src-review copy was not filtered out")
        }
        return failures
    }

    nonisolated static func norm(_ pageID: String?) -> String? {
        guard let raw = pageID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private final class ISOParserBox: @unchecked Sendable {
        let withFractional: ISO8601DateFormatter
        let standard: ISO8601DateFormatter
        init() {
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            self.withFractional = f1
            self.standard = f2
        }
    }

    private nonisolated static let isoParsersLock = OSAllocatedUnfairLock(initialState: ISOParserBox())

    nonisolated static func parseISO(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return isoParsersLock.withLock { box in
            box.withFractional.date(from: trimmed) ?? box.standard.date(from: trimmed)
        }
    }

    nonisolated static func formatElapsed(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 { return "\(clamped)s" }
        let mins = clamped / 60
        let secs = clamped % 60
        if mins < 60 { return String(format: "%dm %02ds", mins, secs) }
        return String(format: "%dh %02dm", mins / 60, mins % 60)
    }
}

// MARK: - Live Observability UI Components

struct V2LiveElapsedLabel: View {
    let startedDate: Date?
    let fallbackSeconds: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let secs: Int = {
                if let startedDate {
                    return max(0, Int(context.date.timeIntervalSince(startedDate)))
                }
                return fallbackSeconds
            }()
            Text(V2LiveSessionsStore.formatElapsed(secs))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
    }
}

struct V2LiveAgentActivityPanel: View {
    let session: V2LiveAgentSession
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            HStack(spacing: 8) {
                V2AgentAvatarView(agentName: session.friendlyAgent, size: compact ? 20 : 22)
                V2PulsingDot(color: V2Theme.focusBlue, size: 7)
                Text("\(session.friendlyAgent) is working")
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer(minLength: 4)
                V2LiveElapsedLabel(
                    startedDate: session.startedDate,
                    fallbackSeconds: session.elapsedSeconds
                )
                .foregroundStyle(V2Theme.focusBlue)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.36), lineWidth: 1))
            }

            if !session.engineDisplay.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("Running on Brain host · \(session.engineDisplay)")
                        .font(V2Theme.micro)
                }
                .foregroundStyle(V2Theme.textSecondary)
            }

            // Current active step highlight (soft blue tinted inset)
            HStack(alignment: .top, spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.8)
                    .padding(.top, 1)
                Text(session.displayActivity)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.focusBlue.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(V2Theme.focusBlue.opacity(0.26), lineWidth: 1)
            )

            // Live step timeline
            let steps = Array(session.recentSteps.suffix(compact ? 5 : 8))
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("LIVE ACTIVITY")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)
                    ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
                        let isLatest = idx == steps.count - 1
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: isLatest ? "arrow.right.circle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(isLatest ? V2Theme.focusBlue : V2Theme.doneGreen)
                                .padding(.top, 2)
                            Text(step.label)
                                .font(.system(size: 12, weight: isLatest ? .medium : .regular))
                                .foregroundStyle(isLatest ? V2Theme.textPrimary : V2Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if !step.shortTime.isEmpty {
                                Text(step.shortTime)
                                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                        }
                    }
                }
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }
}

struct V2AgentReviewSummaryCard: View {
    let review: V2AgentReviewItem
    var compact: Bool = false

    private var accentColor: Color {
        V2Theme.statusColor(.agentReview)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 7, height: 7)
                Text("Ready for your review")
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer(minLength: 4)
                V2StyledChip(
                    text: review.pillarLabel,
                    tint: accentColor,
                    style: .outline
                )
            }

            HStack(spacing: 6) {
                V2AgentAvatarView(agentName: review.friendlyAgent, size: 17)
                Text("Completed by \(review.friendlyAgent)")
                    .font(V2Theme.micro)
                if let when = review.completedShortTime {
                    Text("· \(when)")
                        .font(V2Theme.micro)
                }
            }
            .foregroundStyle(V2Theme.textSecondary)

            if !review.summaryPoints.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(review.summaryPoints.prefix(compact ? 3 : 5).enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(accentColor)
                                .padding(.top, 2)
                            Text(V2PlainText.humanize(point))
                                .font(.system(size: 12.2, weight: .regular))
                                .foregroundStyle(V2Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
        )
    }
}

struct V2DeliverablesSection: View {
    let deliverables: [V2DeliverableItem]
    var compact: Bool = false
    var showHeader: Bool = true

    @State private var openingID: String?
    @State private var downloadingID: String?
    @State private var savedID: String?
    @State private var openError: String?
    @State private var readerTitle: String = ""
    @State private var readerBody: String = ""
    @State private var readerDeliverable: V2DeliverableItem?
    @State private var showReaderSheet = false
    @State private var showArchivedVersions = false
    @State private var copiedURLID: String?

    private var accent: Color { V2Theme.focusBlue }

    /// Hard Rule #30: Completed work and previews only surface the latest version per deliverable.
    /// Superseded previews, zips, videos, localhost apps, and older iteration files are automatically archived.
    static func partitionLatestAndArchived(_ raw: [V2DeliverableItem]) -> (latest: [V2DeliverableItem], archived: [V2DeliverableItem]) {
        guard !raw.isEmpty else { return ([], []) }

        let sorted = raw.sorted { a, b in
            let la = (a.isLocalApp && (a.live ?? false)) ? 1 : 0
            let lb = (b.isLocalApp && (b.live ?? false)) ? 1 : 0
            if la != lb && a.isLocalApp && b.isLocalApp { return la > lb }
            let da = a.updatedDate ?? .distantPast
            let db = b.updatedDate ?? .distantPast
            if da != db { return da > db }
            return a.updated > b.updated
        }

        var latest: [V2DeliverableItem] = []
        var archived: [V2DeliverableItem] = []
        var pickedLocalApp = false
        var pickedVideo = false
        var pickedArchive = false
        var pickedHTML = false
        var seenOtherStems: Set<String> = []

        let newestPrimaryDate: Date? = sorted.first(where: {
            $0.isLocalApp || $0.isHTMLPreview || $0.isVideo || $0.isArchive
        })?.updatedDate
        let newestOverallDate: Date? = sorted.first?.updatedDate

        for item in sorted {
            if item.isLocalApp {
                if !pickedLocalApp {
                    pickedLocalApp = true
                    latest.append(item)
                } else {
                    archived.append(item)
                }
            } else if item.isVideo {
                if !pickedVideo {
                    pickedVideo = true
                    latest.append(item)
                } else {
                    archived.append(item)
                }
            } else if item.isArchive {
                if !pickedArchive {
                    pickedArchive = true
                    latest.append(item)
                } else {
                    archived.append(item)
                }
            } else if item.isHTMLPreview {
                if !pickedHTML {
                    pickedHTML = true
                    latest.append(item)
                } else {
                    archived.append(item)
                }
            } else {
                let stem = normalizedStem(for: item)
                let tooOldForPrimary: Bool = {
                    guard let itemDate = item.updatedDate else { return false }
                    if let ref = newestPrimaryDate, ref.timeIntervalSince(itemDate) > 6 * 3600 {
                        return true
                    }
                    if let ref = newestOverallDate, ref.timeIntervalSince(itemDate) > 24 * 3600 {
                        return true
                    }
                    return false
                }()
                if !seenOtherStems.contains(stem) && !tooOldForPrimary && latest.filter({ !$0.isLocalApp && !$0.isVideo && !$0.isArchive && !$0.isHTMLPreview }).count < 2 {
                    seenOtherStems.insert(stem)
                    latest.append(item)
                } else {
                    archived.append(item)
                }
            }
        }

        if latest.isEmpty, let first = sorted.first {
            latest = [first]
            archived = Array(sorted.dropFirst())
        }
        return (latest, archived)
    }

    private static let stemVersionRegex = #/[-_ ]?v\d+(?:\.\d+)*/#
    private static let stemDateRegex = #/\b20\d{2}[-_]?\d{2}[-_]?\d{2}\b/#
    private static let stemSuffixRegex = #/[-_ ](?:final|draft|old|copy|backup|latest|new|review|rev\d*)\b/#
    private static let stemNonAlnumRegex = #/[^a-z0-9]+/#

    private static func normalizedStem(for item: V2DeliverableItem) -> String {
        let base = (item.shortName as NSString).deletingPathExtension.lowercased()
        let cleaned = base
            .replacing(stemVersionRegex, with: "")
            .replacing(stemDateRegex, with: "")
            .replacing(stemSuffixRegex, with: "")
            .replacing(stemNonAlnumRegex, with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? base : cleaned
    }

    var body: some View {
        let partitioned = Self.partitionLatestAndArchived(deliverables)
        let latest = partitioned.latest
        let archived = partitioned.archived

        if !latest.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 9 : 11) {
                if showHeader {
                    HStack(spacing: 7) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                        Text("LATEST WORK & PREVIEWS")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textSecondary)
                        Spacer()
                        Text("\(latest.count)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textSecondary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(V2Theme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }

                let localApps = latest.filter(\.isLocalApp)
                let videoItems = latest.filter(\.isVideo)
                let archiveItems = latest.filter(\.isArchive)
                let htmlPreviews = latest.filter(\.isHTMLPreview)
                let otherFiles = latest.filter { !$0.isLocalApp && !$0.isVideo && !$0.isArchive && !$0.isHTMLPreview }

                ForEach(localApps) { item in
                    localAppRow(item)
                }

                ForEach(videoItems) { item in
                    videoDeliverableRow(item)
                }

                ForEach(archiveItems) { item in
                    archiveDeliverableRow(item)
                }

                ForEach(htmlPreviews) { item in
                    htmlPreviewRow(item, isLatest: !archived.isEmpty)
                }

                // Latest supporting reports / docs (pure white surface + hairline border)
                if !otherFiles.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(otherFiles) { item in
                            supportingFileRow(item)
                        }
                    }
                }

                // Superseded older versions collapsed cleanly into Archived versions
                if !archived.isEmpty {
                    archivedVersionsDrawer(archived)
                }

                if let openError {
                    Text(openError)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(showHeader ? (compact ? 12 : 14) : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(showHeader ? V2Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(showHeader ? V2Theme.border : Color.clear, lineWidth: showHeader ? 1 : 0)
            )
            .sheet(isPresented: $showReaderSheet) {
                V2DeliverableReaderSheet(
                    title: readerTitle,
                    subtitle: readerDeliverable?.relPath ?? "",
                    content: readerBody,
                    onOpenExternal: {
                        if let target = readerDeliverable {
                            openInBrowser(target, revealInFinder: false)
                        }
                    },
                    onClose: { showReaderSheet = false }
                )
            }
        }
    }

    private func supportingFileRow(_ item: V2DeliverableItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.iconName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V2Theme.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayLabel)
                    .font(.system(size: 12.2, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.friendlySubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(item.relPath)
            Spacer(minLength: 4)
            if item.isReadableMarkdown {
                if item.shortName.lowercased().contains("prompt") {
                    V2SecondaryButton(
                        title: copiedURLID == item.id ? "Copied" : "Copy",
                        systemImage: copiedURLID == item.id ? "checkmark" : "doc.on.doc",
                        compact: true,
                        disabled: openingID != nil || downloadingID != nil
                    ) {
                        copyReadableToClipboard(item)
                    }
                    .help("Copy full contents of \(item.shortName) straight to your MacBook clipboard")
                }
                V2SecondaryButton(
                    title: openingID == item.id ? "Loading…" : "Read",
                    systemImage: "eye",
                    compact: true,
                    disabled: openingID != nil || downloadingID != nil
                ) {
                    openInReader(item)
                }
            } else {
                if item.isDownloadableFile {
                    V2SecondaryButton(
                        title: downloadingID == item.id ? "Saving…" : (savedID == item.id ? "Saved" : "Downloads"),
                        systemImage: savedID == item.id ? "checkmark" : "arrow.down.circle",
                        compact: true,
                        disabled: openingID != nil || downloadingID != nil
                    ) {
                        saveToDownloads(item)
                    }
                    .help("Copy \(item.shortName) from Brain host straight into your MacBook Downloads folder")
                }
                V2SecondaryButton(
                    title: openingID == item.id ? "Opening…" : "Open",
                    systemImage: "arrow.up.right.square",
                    compact: true,
                    disabled: openingID != nil || downloadingID != nil
                ) {
                    openInBrowser(item, revealInFinder: false)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func archivedVersionsDrawer(_ items: [V2DeliverableItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(V2Theme.snappy) {
                    showArchivedVersions.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: showArchivedVersions ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                    Image(systemName: "archivebox")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text("Archived versions (\(items.count))")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                    Spacer(minLength: 4)
                    Text(showArchivedVersions ? "Hide" : "Show")
                        .font(.system(size: 11))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            if showArchivedVersions {
                VStack(spacing: 5) {
                    ForEach(items) { item in
                        supportingFileRow(item)
                            .opacity(0.88)
                    }
                }
            }
        }
    }

    private func localAppRow(_ item: V2DeliverableItem) -> some View {
        let liveGreen = V2Theme.doneGreen
        let isLive = item.live ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(liveGreen)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.displayLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.friendlySubtitle)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                V2StyledChip(
                    text: isLive ? "Live" : "Starts on click",
                    tint: isLive ? liveGreen : V2Theme.focusBlue,
                    style: .outline,
                    pulsingDot: isLive
                )
            }

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: openingID == item.id ? "Opening localhost…" : "Open localhost",
                    systemImage: "desktopcomputer",
                    disabled: openingID != nil
                ) {
                    openLocalhost(item)
                }
                .help("Starts or connects to the local dev server and opens \(item.effectiveLocalhostURL ?? "localhost") smoothly in your browser")

                if let urlStr = item.effectiveLocalhostURL {
                    V2SecondaryButton(
                        title: copiedURLID == item.id ? "Copied" : "Copy URL",
                        systemImage: copiedURLID == item.id ? "checkmark" : "doc.on.doc",
                        compact: true,
                        disabled: openingID != nil
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(urlStr, forType: .string)
                        copiedURLID = item.id
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            await MainActor.run {
                                if copiedURLID == item.id { copiedURLID = nil }
                            }
                        }
                    }
                    .help("Copy \(urlStr)")
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func openLocalhost(_ item: V2DeliverableItem) {
        openingID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.openLocalhostPreview(item)
                await MainActor.run { openingID = nil }
            } catch {
                await MainActor.run {
                    openingID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }

    private func videoDeliverableRow(_ item: V2DeliverableItem) -> some View {
        let videoAccent = V2Theme.focusBlue
        let isBusy = openingID != nil || downloadingID != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "film.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(videoAccent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.friendlySubtitle)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .help(item.relPath)
                Spacer(minLength: 4)
                if let dateStamp = item.formattedDate {
                    V2StyledChip(text: dateStamp, tint: videoAccent, style: .outline)
                        .fixedSize()
                }
            }

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: downloadingID == item.id ? "Saving to Downloads…" : (savedID == item.id ? "Saved to Downloads" : "Save to Downloads"),
                    systemImage: savedID == item.id ? "checkmark.circle.fill" : "arrow.down.circle.fill",
                    disabled: isBusy
                ) {
                    saveToDownloads(item)
                }
                .help("Transfers \(item.shortName) from Brain host directly into ~/Downloads and reveals it in Finder")

                V2SecondaryButton(
                    title: openingID == item.id ? "Opening…" : "Play",
                    systemImage: "play.fill",
                    compact: true,
                    disabled: isBusy
                ) {
                    openInBrowser(item, revealInFinder: false)
                }
                .help("Pulls from Brain host and plays in QuickTime Player on this Mac")
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func archiveDeliverableRow(_ item: V2DeliverableItem) -> some View {
        let zipAccent = V2Theme.focusBlue
        let isBusy = openingID != nil || downloadingID != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(zipAccent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.friendlySubtitle)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .help(item.relPath)
                Spacer(minLength: 4)
                if let dateStamp = item.formattedDate {
                    V2StyledChip(text: dateStamp, tint: zipAccent, style: .outline)
                        .fixedSize()
                }
            }

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: downloadingID == item.id ? "Saving to Downloads…" : (savedID == item.id ? "Saved to Downloads" : "Save to Downloads"),
                    systemImage: savedID == item.id ? "checkmark.circle.fill" : "arrow.down.circle.fill",
                    disabled: isBusy
                ) {
                    saveToDownloads(item)
                }
                .help("Transfers \(item.shortName) from Brain host directly into ~/Downloads and reveals it in Finder")

                V2SecondaryButton(
                    title: openingID == item.id ? "Opening…" : "Reveal",
                    systemImage: "folder",
                    compact: true,
                    disabled: isBusy
                ) {
                    openInBrowser(item, revealInFinder: true)
                }
                .help("Syncs \(item.shortName) from Brain host and reveals it in Finder")
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func copyReadableToClipboard(_ item: V2DeliverableItem) {
        openingID = item.id
        openError = nil
        Task {
            let text = await V2LiveSessionsStore.shared.readDeliverableText(item)
            await MainActor.run {
                openingID = nil
                if let text, !text.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copiedURLID = item.id
                    V2LiveSessionsStore.shared.onMacBookActionCompleted?("Copied \(item.shortName) to clipboard")
                    Task {
                        try? await Task.sleep(for: .seconds(2.2))
                        await MainActor.run {
                            if copiedURLID == item.id { copiedURLID = nil }
                        }
                    }
                } else {
                    openError = "Couldn't load \(item.shortName) from Brain host."
                }
            }
        }
    }

    private func saveToDownloads(_ item: V2DeliverableItem) {
        downloadingID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.saveDeliverableToDownloads(item, openAfter: false, revealInFinder: true)
                await MainActor.run {
                    downloadingID = nil
                    savedID = item.id
                }
                try? await Task.sleep(for: .seconds(3.0))
                await MainActor.run {
                    if savedID == item.id { savedID = nil }
                }
            } catch {
                await MainActor.run {
                    downloadingID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }

    private func htmlPreviewRow(_ item: V2DeliverableItem, isLatest: Bool = false) -> some View {
        let reviewGreen = V2Theme.statusColor(.agentReview)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "safari.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(reviewGreen)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.friendlySubtitle)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .help(item.relPath)
                Spacer(minLength: 4)
                if let dateStamp = item.formattedDate {
                    V2StyledChip(text: isLatest ? "Latest · \(dateStamp)" : dateStamp, tint: reviewGreen, style: .outline)
                        .fixedSize()
                }
            }

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: openingID == item.id ? "Opening preview…" : "Open HTML preview in browser",
                    systemImage: "safari.fill",
                    disabled: openingID != nil
                ) {
                    openInBrowser(item, revealInFinder: false)
                }
                .help("Syncs the full HTML preview bundle (CSS + assets) from Brain host and opens it in your browser")

                V2SecondaryButton(
                    title: "Folder",
                    systemImage: "folder",
                    compact: true,
                    disabled: openingID != nil
                ) {
                    openInBrowser(item, revealInFinder: true)
                }
                .help("Reveal synced preview files in Finder")
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func openInBrowser(_ item: V2DeliverableItem, revealInFinder: Bool) {
        openingID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.openDeliverable(item, revealInFinder: revealInFinder)
                await MainActor.run { openingID = nil }
            } catch {
                await MainActor.run {
                    openingID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }

    private func openInReader(_ item: V2DeliverableItem) {
        openingID = item.id
        openError = nil
        Task {
            let text = await V2LiveSessionsStore.shared.readDeliverableText(item)
            await MainActor.run {
                openingID = nil
                if let text, !text.isEmpty {
                    readerTitle = item.displayLabel
                    readerBody = text
                    readerDeliverable = item
                    showReaderSheet = true
                } else {
                    openError = "Couldn't load \(item.shortName) from Brain host."
                }
            }
        }
    }
}

private struct V2DeliverableReaderSheet: View {
    let title: String
    let subtitle: String
    let content: String
    let onOpenExternal: () -> Void
    let onClose: () -> Void

    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
                Spacer()
                V2SecondaryButton(title: copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                    copied = true
                }
                V2SecondaryButton(title: "Open file", systemImage: "arrow.up.right.square", compact: true) {
                    onOpenExternal()
                }
                V2PrimaryButton(title: "Done") {
                    onClose()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                Text(content)
                    .font(.system(size: 13, design: .default))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
        .frame(width: 720, height: 560)
        .background(V2Theme.windowBackground)
    }
}
#endif
