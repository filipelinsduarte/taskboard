#if os(macOS)
import Foundation
import Observation
import os
import Shared

/// Background actor owning all SQLite store operations, filesystem connection checks,
/// per-item derived caching, priority calculation, and TaskPriority sorting
/// so the main actor never blocks on disk I/O, SQLite queries, or draft parsing.
private actor V2StoreWorker {
    struct RefreshSnapshot: Sendable {
        let notionStatus: String
        let notionNeedsConnection: Bool
        let notionLastSync: Date?
        let pendingWrites: Int
        let slackWebhookConfigured: Bool
        let agentRouting: V2AgentRoutingStatus
        let revision: Int
        let dataChanged: Bool
        let records: [String: TaskRecord]
        let sortedItems: [TodoItem]
        let priorities: [String: TodoPriority]
        let derivedByID: [String: V2ItemDerived]
        let sortedClients: [String]
        let presentOrigins: Set<TaskOrigin>
        let availableOrigins: [TaskOrigin]
        let sessionLinksByTaskID: [String: TaskSessionLink]
    }

    private let openStore: @Sendable () throws -> TaskStore
    private let derivedCache = V2DerivedItemCache()
    private var hasOpenedOnce = false
    private var cachedTodoByID: [String: (record: TaskRecord, item: TodoItem)] = [:]
    private var lastPriorityInputs: [V2PriorityEngine.PriorityInputItem] = []
    private var lastEffectivePriorities: [String: TodoPriority] = [:]
    private var lastSortedIDs: [String] = []

    init(openStore: @escaping @Sendable () throws -> TaskStore) {
        self.openStore = openStore
    }

    func fetchRefreshSnapshot(lastRevision: Int?) throws -> RefreshSnapshot {
        let openStart = DispatchTime.now().uptimeNanoseconds
        let wasCold = !hasOpenedOnce

        let slackWebhook = V2ConnectionsHelper.checkSlackWebhookConfigured()
        let routing = V2ConnectionsHelper.checkAgentRouting()

        let store = try openStore()
        hasOpenedOnce = true
        let nextStatus = try store.state(NotionSyncState.status) ?? "Connect Notion"
        let nextNeedsConnection = V2ConnectionsHelper.hasNotionConnectionPrefix(nextStatus)
        let nextLastSync = V2ConnectionsHelper.parseNotionWatermark(try store.state("notion.watermark"))
        let nextPending = try store.notionPendingCount()
        let revision = try store.changeRevision()
        let openMs = Double(DispatchTime.now().uptimeNanoseconds &- openStart) / 1_000_000.0

        if let lastRevision, revision == lastRevision {
            if wasCold {
                V2Perf.shared.record(event: "model.refresh.open", ms: openMs, detail: "cold")
            }
            return RefreshSnapshot(
                notionStatus: nextStatus,
                notionNeedsConnection: nextNeedsConnection,
                notionLastSync: nextLastSync,
                pendingWrites: nextPending,
                slackWebhookConfigured: slackWebhook,
                agentRouting: routing,
                revision: revision,
                dataChanged: false,
                records: [:],
                sortedItems: [],
                priorities: [:],
                derivedByID: [:],
                sortedClients: [],
                presentOrigins: [],
                availableOrigins: V2Model.baseOrigins,
                sessionLinksByTaskID: [:]
            )
        }

        V2Perf.shared.record(
            event: "model.refresh.open",
            ms: openMs,
            detail: wasCold ? "cold" : "rev \(revision)"
        )

        // 1. SQLite list + agent-note filter + cached TaskRecord -> TodoItem decoding
        let listToken = V2Perf.shared.begin("ModelRefreshList", event: "model.refresh.list")
        let sqlStart = DispatchTime.now().uptimeNanoseconds
        let listed = try store.list()
        let sqlMs = Double(DispatchTime.now().uptimeNanoseconds &- sqlStart) / 1_000_000.0

        let decodeStart = DispatchTime.now().uptimeNanoseconds
        // Filter out internal "Agent note from..." cards in one place so every view, counter,
        // search result, and navigator order inherits it while keeping rows intact in SQLite.
        let filteredRecords = listed.filter { !V2Model.isAgentNote($0.input.title) }
        var records: [String: TaskRecord] = [:]
        records.reserveCapacity(filteredRecords.count)
        var items: [TodoItem] = []
        items.reserveCapacity(filteredRecords.count)
        var nextCachedTodos: [String: (record: TaskRecord, item: TodoItem)] = [:]
        nextCachedTodos.reserveCapacity(filteredRecords.count)
        var decodedCount = 0

        for record in filteredRecords {
            records[record.id] = record
            let item: TodoItem
            if let cached = cachedTodoByID[record.id], cached.record == record {
                item = cached.item
            } else {
                item = record.todo
                decodedCount += 1
            }
            nextCachedTodos[record.id] = (record, item)
            items.append(item)
        }
        cachedTodoByID = nextCachedTodos
        let decodeMs = Double(DispatchTime.now().uptimeNanoseconds &- decodeStart) / 1_000_000.0
        _ = V2Perf.shared.end(
            listToken,
            detail: String(format: "%d items (%d decoded, sql %.1fms, todo %.1fms)", items.count, decodedCount, sqlMs, decodeMs)
        )

        // 2. Session links
        let linksToken = V2Perf.shared.begin("ModelRefreshSessionLinks", event: "model.refresh.sessionLinks")
        var byTask: [String: TaskSessionLink] = [:]
        if let links = try? store.sessionLinks() {
            byTask.reserveCapacity(links.count)
            for link in links {
                byTask[link.taskID] = link
            }
        }
        _ = V2Perf.shared.end(linksToken, detail: "\(byTask.count) links")

        // 3. Per-item derived data + effective priorities + TaskPriority.sorted order (all off-main)
        let prioritiesToken = V2Perf.shared.begin("ModelRefreshPriorities", event: "model.refresh.priorities")
        let now = Date()
        let calendar = Calendar.current
        var derivedByID: [String: V2ItemDerived] = [:]
        derivedByID.reserveCapacity(items.count)
        var priorityInputs: [V2PriorityEngine.PriorityInputItem] = []
        priorityInputs.reserveCapacity(items.count)
        var derivedHits = 0
        var derivedMisses = 0

        for item in items {
            let (derived, hit) = derivedCache.derive(for: item, record: records[item.id], now: now, calendar: calendar)
            if hit {
                derivedHits += 1
            } else {
                derivedMisses += 1
            }
            derivedByID[item.id] = derived
            priorityInputs.append(
                V2PriorityEngine.PriorityInputItem(
                    id: item.id,
                    status: item.status,
                    priority: item.priority,
                    score: derived.score,
                    scoreWithoutPriority: derived.scoreWithoutPriority,
                    duePoints: derived.duePoints,
                    due: item.due,
                    updatedAt: item.updatedAt,
                    hasMessageDraft: derived.hasMessageDraft
                )
            )
        }

        let sortedItems: [TodoItem]
        let priorities: [String: TodoPriority]
        let prioritiesDetail: String

        if !lastSortedIDs.isEmpty,
           lastSortedIDs.count == items.count,
           priorityInputs == lastPriorityInputs {
            // Priority inputs did not change: reuse cached effectivePriorities and sorted order.
            let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            let rebuilt = lastSortedIDs.compactMap { itemsByID[$0] }
            if rebuilt.count == items.count {
                sortedItems = rebuilt
                priorities = lastEffectivePriorities
                prioritiesDetail = "reused (\(items.count) items)"
            } else {
                let computed = V2PriorityEngine.computePrioritiesAndSorted(items: items, derivedByID: derivedByID)
                sortedItems = computed.sortedItems
                priorities = computed.effectivePriorities
                lastPriorityInputs = priorityInputs
                lastEffectivePriorities = priorities
                lastSortedIDs = sortedItems.map(\.id)
                prioritiesDetail = "\(items.count) items (hit \(derivedHits)/miss \(derivedMisses))"
            }
        } else {
            let computed = V2PriorityEngine.computePrioritiesAndSorted(items: items, derivedByID: derivedByID)
            sortedItems = computed.sortedItems
            priorities = computed.effectivePriorities
            lastPriorityInputs = priorityInputs
            lastEffectivePriorities = priorities
            lastSortedIDs = sortedItems.map(\.id)
            prioritiesDetail = "\(items.count) items (hit \(derivedHits)/miss \(derivedMisses))"
        }
        _ = V2Perf.shared.end(prioritiesToken, detail: prioritiesDetail)

        // Precompute sidebar client and origin lists off-main
        let sortedClients = Set(items.compactMap(\.client).filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let presentOrigins = Set(items.map(\.displayOrigin))
        let extraOrigins = TaskOrigin.allCases.filter { !V2Model.baseOrigins.contains($0) && presentOrigins.contains($0) }
        let availableOrigins = V2Model.baseOrigins + extraOrigins

        return RefreshSnapshot(
            notionStatus: nextStatus,
            notionNeedsConnection: nextNeedsConnection,
            notionLastSync: nextLastSync,
            pendingWrites: nextPending,
            slackWebhookConfigured: slackWebhook,
            agentRouting: routing,
            revision: revision,
            dataChanged: true,
            records: records,
            sortedItems: sortedItems,
            priorities: priorities,
            derivedByID: derivedByID,
            sortedClients: sortedClients,
            presentOrigins: presentOrigins,
            availableOrigins: availableOrigins,
            sessionLinksByTaskID: byTask
        )
    }

    func patchStatus(id: String, status: TodoStatus, revision: Int) throws {
        let store = try openStore()
        _ = try store.patch(id: id, .init(status: status, revision: revision))
    }

    func patchStatusAndDue(id: String, status: TodoStatus, dueISO: String, revision: Int) throws {
        let store = try openStore()
        var patch = TaskPatch(status: status, revision: revision)
        patch.due = dueISO
        _ = try store.patch(id: id, patch)
    }

    func requestSync() throws {
        let store = try openStore()
        try store.setState(NotionSyncState.request, UUID().uuidString)
    }

    func approve(id: String, revision: Int, editedBody: String?) throws {
        let store = try openStore()
        try store.approve(id: id, revision: revision, editedBody: editedBody)
    }
}

@MainActor
@Observable
final class V2Model {
    private let worker: V2StoreWorker
    private let notionSync = NotionSyncService()
    private var lastAutoSyncAttemptAt: Date?
    let revisionStore: V2RevisionStore

    init(
        openStore: @escaping @Sendable () throws -> TaskStore = { try TaskStore.openLive() },
        revisionStore: V2RevisionStore? = nil
    ) {
        self.worker = V2StoreWorker(openStore: openStore)
        self.revisionStore = revisionStore ?? V2RevisionStore()
        self.liveSessions.onReachabilityChanged = { [weak self] reachable, latencyMs, route in
            guard let self else { return }
            var next = self.agentRouting
            next.brainReachable = reachable
            next.activeRunCount = self.liveSessions.activeByPageID.count
            next.latencyMs = latencyMs
            next.routeLabel = route
            if self.agentRouting != next {
                self.agentRouting = next
            }
        }
        self.liveSessions.onLiveStateChanged = { [weak self] in
            self?.syncNotificationCenter()
        }
    }

    nonisolated static let baseOrigins: [TaskOrigin] = [.brainAgent, .claude, .codex, .email, .slack, .manual]

    /// Tasks in exact `TaskPriority.sorted` order (computed off-main in `V2StoreWorker`).
    private(set) var items: [TodoItem] = []
    var sortedItems: [TodoItem] { items }
    private(set) var records: [String: TaskRecord] = [:]
    private(set) var effectivePriorities: [String: TodoPriority] = [:]
    private(set) var derivedByID: [String: V2ItemDerived] = [:]
    private(set) var sortedClients: [String] = []
    private(set) var presentOrigins: Set<TaskOrigin> = []
    private(set) var availableOrigins: [TaskOrigin] = V2Model.baseOrigins
    private(set) var sessionLinksByTaskID: [String: TaskSessionLink] = [:]
    private(set) var dataVersion: Int = 0
    private(set) var notionStatus = "Checking Notion…"
    private(set) var notionNeedsConnection = true
    private(set) var notionLastSync: Date?
    private(set) var pendingWrites = 0
    private(set) var gmailAccount: String?
    private(set) var slackWebhookConfigured = false
    private(set) var agentRouting: V2AgentRoutingStatus = V2AgentRoutingStatus(
        inboxExists: true,
        scriptExists: true,
        inboxDisplayPath: "~/.taskboard/inbox",
        scriptDisplayPath: "~/mac-menubar-widget/scripts/taskos-v2-route.py"
    )
    private(set) var loaded = false
    private(set) var syncing = false
    let liveSessions = V2LiveSessionsStore.shared
    let reconcileHighlights = V2ReconcileHighlightsStore.shared
    let notificationCenter = V2NotificationCenterStore.shared
    var error: String?
    private var readError: String?
    private var lastRevision: Int?
    private var isRefreshing = false
    private var pendingRefresh = false
    private var optimisticMutations: [String: (status: TodoStatus, nonce: Int)] = [:]
    private var mutationNonce = 0
    private var prewarmTask: Task<Void, Never>?

    nonisolated static func isAgentNote(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix("agent note from")
    }

    var notionLevel: V2ConnectionLevel {
        V2ConnectionsHelper.notionLevel(
            status: notionStatus,
            lastSync: notionLastSync,
            pendingWrites: pendingWrites
        )
    }

    var notionSidebarDetail: String {
        V2ConnectionsHelper.notionSidebarDetail(
            status: notionStatus,
            lastSync: notionLastSync,
            pendingWrites: pendingWrites,
            level: notionLevel
        )
    }

    func refreshConnections() {
        let nextGmail = V2ConnectionsHelper.readGmailConnectedAccount()
        if gmailAccount != nextGmail { gmailAccount = nextGmail }
    }

    func refresh() {
        if isRefreshing {
            pendingRefresh = true
            return
        }
        Task { @MainActor in
            await refreshAsync()
        }
    }

    func refreshAsync() async {
        if isRefreshing {
            pendingRefresh = true
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            if pendingRefresh {
                pendingRefresh = false
                refresh()
            }
        }

        let refreshToken = V2Perf.shared.begin("ModelRefresh", event: "model.refresh")
        reconcileHighlights.reload()
        let currentRev = lastRevision
        do {
            let snapshot = try await worker.fetchRefreshSnapshot(lastRevision: currentRev)

            if snapshot.dataChanged {
                let publishToken = V2Perf.shared.begin("ModelRefreshPublish", event: "model.refresh.publish")
                refreshConnections()
                if notionStatus != snapshot.notionStatus { notionStatus = snapshot.notionStatus }
                if notionNeedsConnection != snapshot.notionNeedsConnection { notionNeedsConnection = snapshot.notionNeedsConnection }
                if notionLastSync != snapshot.notionLastSync { notionLastSync = snapshot.notionLastSync }
                if pendingWrites != snapshot.pendingWrites { pendingWrites = snapshot.pendingWrites }
                if slackWebhookConfigured != snapshot.slackWebhookConfigured { slackWebhookConfigured = snapshot.slackWebhookConfigured }
                var liveRouting = snapshot.agentRouting
                liveRouting.brainReachable = liveSessions.brainReachable
                liveRouting.activeRunCount = liveSessions.activeByPageID.count
                liveRouting.latencyMs = liveSessions.lastLatencyMs
                liveRouting.routeLabel = liveSessions.lastRoute
                if agentRouting != liveRouting { agentRouting = liveRouting }

                if optimisticMutations.isEmpty {
                    records = snapshot.records
                    items = snapshot.sortedItems
                    effectivePriorities = snapshot.priorities
                    derivedByID = snapshot.derivedByID
                } else {
                    var mergedItems = snapshot.sortedItems
                    var mergedRecords = snapshot.records
                    // Preserve any in-flight optimistic status mutations until their background write commits
                    for (id, pending) in optimisticMutations {
                        if let idx = mergedItems.firstIndex(where: { $0.id == id }) {
                            mergedItems[idx].status = pending.status
                        }
                        mergedRecords[id]?.input.status = pending.status
                    }
                    let recomputed = V2PriorityEngine.recomputeFromCachedDerived(
                        items: mergedItems,
                        existingDerived: snapshot.derivedByID
                    )
                    records = mergedRecords
                    items = recomputed.sortedItems
                    effectivePriorities = recomputed.effectivePriorities
                    derivedByID = recomputed.derivedByID
                }

                sortedClients = snapshot.sortedClients
                presentOrigins = snapshot.presentOrigins
                availableOrigins = snapshot.availableOrigins
                sessionLinksByTaskID = snapshot.sessionLinksByTaskID
                loaded = true
                lastRevision = snapshot.revision
                dataVersion += 1
                if error == readError { error = nil }
                readError = nil
                _ = V2Perf.shared.end(publishToken, detail: "\(items.count) items")
                _ = V2Perf.shared.end(refreshToken, detail: "rev \(snapshot.revision), \(items.count) items")

                let itemsForPrewarm = items
                prewarmTask?.cancel()
                prewarmTask = Task.detached(priority: .utility) {
                    V2ActionParseCache.shared.prewarm(items: itemsForPrewarm)
                }
            } else {
                refreshConnections()
                if notionStatus != snapshot.notionStatus { notionStatus = snapshot.notionStatus }
                if notionNeedsConnection != snapshot.notionNeedsConnection { notionNeedsConnection = snapshot.notionNeedsConnection }
                if notionLastSync != snapshot.notionLastSync { notionLastSync = snapshot.notionLastSync }
                if pendingWrites != snapshot.pendingWrites { pendingWrites = snapshot.pendingWrites }
                if slackWebhookConfigured != snapshot.slackWebhookConfigured { slackWebhookConfigured = snapshot.slackWebhookConfigured }
                var liveRouting = snapshot.agentRouting
                liveRouting.brainReachable = liveSessions.brainReachable
                liveRouting.activeRunCount = liveSessions.activeByPageID.count
                liveRouting.latencyMs = liveSessions.lastLatencyMs
                liveRouting.routeLabel = liveSessions.lastRoute
                if agentRouting != liveRouting { agentRouting = liveRouting }
                if !loaded { loaded = true }
                if error == readError { error = nil }
                readError = nil
                _ = V2Perf.shared.end(refreshToken, detail: "unchanged")
            }
            syncNotificationCenter()
            maybeTriggerAutoNotionSync()
        } catch {
            readError = "Couldn’t load your tasks. \(V2PlainText.friendlyError(error))"
            self.error = readError
            _ = V2Perf.shared.end(refreshToken, detail: "error")
        }
    }

    private func recomputeOptimisticOrderAndPriorities() {
        let recomputed = V2PriorityEngine.recomputeFromCachedDerived(
            items: items,
            existingDerived: derivedByID
        )
        items = recomputed.sortedItems
        effectivePriorities = recomputed.effectivePriorities
        derivedByID = recomputed.derivedByID
    }

    private func maybeTriggerAutoNotionSync() {
        guard !syncing else { return }
        let now = Date()
        let lowerStatus = notionStatus.lowercased()
        let staleOfflineStatus = lowerStatus.contains("offline") || lowerStatus.contains("temporarily unavailable")
        let throttle: TimeInterval = staleOfflineStatus ? 30 : 180
        if let lastAttempt = lastAutoSyncAttemptAt, now.timeIntervalSince(lastAttempt) < throttle {
            return
        }
        let staleWatermark = notionLastSync.map { now.timeIntervalSince($0) >= 180 } ?? true
        if notionNeedsConnection || staleWatermark || staleOfflineStatus {
            lastAutoSyncAttemptAt = now
            syncNow()
        }
    }

    private static func isTransientSyncError(_ error: Error) -> Bool {
        if let syncErr = error as? NotionSyncError {
            return syncErr == .temporary || syncErr == .rateLimit
        }
        if error is URLError {
            return true
        }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
    }

    func syncNow() {
        guard !syncing else { return }
        syncing = true
        lastAutoSyncAttemptAt = Date()
        Task {
            defer {
                Task { @MainActor in
                    self.syncing = false
                }
            }
            do {
                let token = await Task.detached(priority: .utility) {
                    V2Keychain.read(
                        service: V2Keychain.notionService,
                        account: V2Keychain.notionAccount
                    )
                }.value

                guard let token, !token.isEmpty else {
                    await MainActor.run {
                        self.error = "Notion key isn’t available on this Mac. Open Connections to link Notion."
                    }
                    await refreshAsync()
                    return
                }

                let store = try await Task.detached(priority: .utility) {
                    try TaskStore.openLive()
                }.value
                do {
                    try await notionSync.sync(store: store, token: token)
                } catch where Self.isTransientSyncError(error) {
                    // Retry once silently after a short pause so brief network or lock blips never surface as offline.
                    try? await Task.sleep(for: .seconds(1.8))
                    try await notionSync.sync(store: store, token: token)
                }
                let successMessage = (try? NotionSyncState.successMessage(store: store)) ?? "Synced"
                try? store.setState(NotionSyncState.status, successMessage)
                await MainActor.run {
                    self.error = nil
                    self.lastRevision = nil
                }
                await refreshAsync()
            } catch {
                let recentlySynced = await MainActor.run {
                    self.notionLastSync.map { Date().timeIntervalSince($0) < 600 } ?? false
                }
                await MainActor.run {
                    // Do not flash a scary offline banner on transient network blips when we synced recently;
                    // local changes stay safely queued and the next sync will pick them up.
                    if Self.isTransientSyncError(error) && recentlySynced {
                        self.error = nil
                    } else {
                        self.error = "Couldn’t sync Notion right now. \(V2PlainText.friendlyError(error))"
                    }
                }
                await refreshAsync()
            }
        }
    }

    @discardableResult
    func finish(_ item: TodoItem) -> Bool {
        move(id: item.id, to: .done)
    }

    @discardableResult
    func archive(_ item: TodoItem) -> Bool {
        move(id: item.id, to: .archived)
    }

    /// Marks the task approved and moves it to In progress optimistically,
    /// persisting via `TaskStore.approve` or `store.patch` on the background worker.
    @discardableResult
    func approveForSend(_ item: TodoItem, editedBody: String?) -> Bool {
        let latest = items.first(where: { $0.id == item.id }) ?? item
        guard let revision = latest.storeRevision else { return false }
        let hasNotionPage = records[latest.id]?.notionPageID != nil
        let cappedBody = Self.cappedApprovalBody(editedBody)
        let shouldUseApprove = hasNotionPage && latest.canReview && !latest.isApproved && latest.structuredAction != nil

        // Optimistic UI update immediately on MainActor
        let token = V2Perf.shared.begin("StatusChange", event: "status.change")
        mutationNonce += 1
        let nonce = mutationNonce
        let previousItem = latest
        let previousRecord = records[latest.id]

        if let index = items.firstIndex(where: { $0.id == latest.id }) {
            items[index].status = .inProgress
            items[index].isApproved = true
        }
        records[latest.id]?.input.status = .inProgress
        if records[latest.id]?.approvedAt == nil {
            records[latest.id]?.approvedAt = ISO8601DateFormatter().string(from: Date())
        }
        optimisticMutations[latest.id] = (.inProgress, nonce)
        recomputeOptimisticOrderAndPriorities()
        dataVersion += 1
        _ = V2Perf.shared.end(token, detail: "approve->in_progress")

        Task {
            do {
                // TaskBoard v2 writes decisions directly to Notion page blocks via V2RevisionService;
                // avoid enqueueing /v1/comments approval comments that fail on integrations without Comments permission.
                if previousItem.status != .inProgress {
                    try await worker.patchStatus(id: latest.id, status: .inProgress, revision: revision)
                }
                _ = shouldUseApprove
                _ = cappedBody
                await MainActor.run {
                    if self.optimisticMutations[latest.id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: latest.id)
                    }
                    self.error = nil
                    self.lastRevision = nil
                }
                await refreshAsync()
            } catch {
                await MainActor.run {
                    if self.optimisticMutations[latest.id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: latest.id)
                        if let rollbackIdx = self.items.firstIndex(where: { $0.id == latest.id }) {
                            self.items[rollbackIdx] = previousItem
                        }
                        if let previousRecord {
                            self.records[latest.id] = previousRecord
                        }
                        self.recomputeOptimisticOrderAndPriorities()
                        self.dataVersion += 1
                    }
                    self.error = "Couldn’t save your approval. \(V2PlainText.friendlyError(error))"
                }
            }
        }
        return true
    }

    func sessionLink(for item: TodoItem) -> TaskSessionLink? {
        sessionLinksByTaskID[item.id]
    }

    private static func cappedApprovalBody(_ body: String?) -> String? {
        guard let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.utf8.count <= 8192 { return trimmed }
        var prefix = trimmed.utf8.prefix(8192)
        while let idx = prefix.indices.last, String(bytes: prefix, encoding: .utf8) == nil {
            prefix = prefix[..<idx]
        }
        return String(decoding: prefix, as: UTF8.self)
    }

    func effectiveStatus(for item: TodoItem) -> TodoStatus {
        // Done / Archived locally always wins immediately
        if item.status == .done || item.status == .archived {
            return item.status
        }
        let pid = notionPageID(for: item)
        // Active session on Brain host ALWAYS surfaces immediately in Agents working!
        if liveSessions.activeSession(forPageID: pid) != nil {
            return .inProgress
        }
        if item.status == .agentReview {
            return .agentReview
        }
        // Finished autonomous work waiting for review surfaces immediately in Agent review!
        if item.status == .needsMe, liveSessions.reviewItem(forPageID: pid) != nil {
            return .agentReview
        }
        return item.status
    }

    func liveSession(for item: TodoItem) -> V2LiveAgentSession? {
        liveSessions.activeSession(forPageID: notionPageID(for: item))
    }

    func reviewItem(for item: TodoItem) -> V2AgentReviewItem? {
        liveSessions.reviewItem(forPageID: notionPageID(for: item))
    }

    func deliverables(for item: TodoItem) -> [V2DeliverableItem] {
        liveSessions.deliverables(forPageID: notionPageID(for: item))
    }

    func reconcileHighlight(for item: TodoItem) -> V2ReconcileHighlight? {
        guard item.status != .done && item.status != .archived else { return nil }
        return reconcileHighlights.highlight(forPageID: notionPageID(for: item))
    }

    func dismissReconcileHighlight(for item: TodoItem) {
        reconcileHighlights.dismiss(pageID: notionPageID(for: item))
        syncNotificationCenter()
        dataVersion += 1
    }

    func syncNotificationCenter() {
        notificationCenter.sync(
            signals: liveSessions.agentSignalsByPageID,
            reviewItems: liveSessions.reviewByPageID,
            highlights: reconcileHighlights.byPageID,
            items: items,
            records: records,
            activePageIDs: Set(liveSessions.activeByPageID.keys)
        )
    }

    func agentSignal(for item: TodoItem) -> V2AgentCardSignal? {
        guard item.status != .done && item.status != .archived else { return nil }
        return notificationCenter.signal(forPageID: notionPageID(for: item))
    }

    func hasUnreadNotification(for item: TodoItem) -> Bool {
        guard item.status != .done && item.status != .archived else { return false }
        return notificationCenter.hasUnread(forPageID: notionPageID(for: item))
    }

    func markCardNotificationsRead(_ item: TodoItem) {
        notificationCenter.markRead(pageID: notionPageID(for: item))
    }

    func dismissAgentSignal(for item: TodoItem) {
        notificationCenter.dismissSignal(pageID: notionPageID(for: item))
    }

    func isRetryingAgent(for item: TodoItem) -> Bool {
        notificationCenter.isRetrying(pageID: notionPageID(for: item))
    }

    func retryStuckAgent(for item: TodoItem, onResult: @escaping @MainActor (Bool, String) -> Void) {
        guard let pageID = notionPageID(for: item) else {
            onResult(false, "No Notion card ID linked for retry")
            return
        }
        notificationCenter.retryStuckAgent(pageID: pageID, onResult: onResult)
    }

    /// Moves a task into `Follow-ups` (`.waiting`) and sets a future reminder date (`Deadline`) in both
    /// local SQLite and Notion so it stays off Needs me & Backlog until the reminder date or an early reply.
    @discardableResult
    func scheduleFollowUp(_ item: TodoItem, preset: V2FollowUpPreset) -> (ok: Bool, dateLabel: String) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            return (false, "")
        }
        let targetDate = preset.targetDate()
        let dueISO = V2FollowUpPreset.isoDateString(targetDate)
        let dateLabel = V2FollowUpPreset.shortDisplayLabel(targetDate)
        let pageID = records[item.id]?.notionPageID
        let wasReviewOverlay = effectiveStatus(for: items[index]) == .agentReview
        if wasReviewOverlay {
            liveSessions.clearReview(pageID: pageID, reason: "follow_up_scheduled")
        }

        let previousItem = items[index]
        let previousRecord = records[item.id]
        guard let revision = previousItem.storeRevision else {
            return (false, dateLabel)
        }

        mutationNonce += 1
        let nonce = mutationNonce
        items[index].status = .waiting
        items[index].due = targetDate
        items[index].hasDateOnlyDue = true
        records[item.id]?.input.status = .waiting
        records[item.id]?.input.due = dueISO
        optimisticMutations[item.id] = (.waiting, nonce)
        recomputeOptimisticOrderAndPriorities()
        dataVersion += 1

        Task {
            do {
                try await worker.patchStatusAndDue(id: item.id, status: .waiting, dueISO: dueISO, revision: revision)
                if let pageID {
                    await Self.patchNotionFollowUpReminder(pageID: pageID, dueISO: dueISO, dateLabel: dateLabel)
                }
                await MainActor.run {
                    if self.optimisticMutations[item.id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: item.id)
                    }
                    self.error = nil
                    self.lastRevision = nil
                }
                await refreshAsync()
            } catch {
                await MainActor.run {
                    if self.optimisticMutations[item.id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: item.id)
                        if let rollbackIndex = self.items.firstIndex(where: { $0.id == item.id }) {
                            self.items[rollbackIndex] = previousItem
                        }
                        if let previousRecord {
                            self.records[item.id] = previousRecord
                        }
                        self.recomputeOptimisticOrderAndPriorities()
                        self.dataVersion += 1
                    }
                    self.error = "Couldn't schedule follow-up reminder. \(V2PlainText.friendlyError(error))"
                }
            }
        }
        return (true, dateLabel)
    }

    private final class FollowUpNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private nonisolated static let followUpNotionSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg, delegate: FollowUpNoRedirectDelegate(), delegateQueue: nil)
    }()

    private nonisolated static func patchNotionFollowUpReminder(pageID: String, dueISO: String, dateLabel: String) async {
        guard let token = V2Keychain.read(service: V2Keychain.notionService, account: V2Keychain.notionAccount),
              !token.isEmpty else {
            return
        }
        guard let cleanID = V2ChiefService.validatePageID(pageID),
              let url = URL(string: "https://api.notion.com/v1/pages/\(cleanID)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.timeoutInterval = 15
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2022-06-28", forHTTPHeaderField: "Notion-Version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "properties": [
                "Status": ["status": ["name": "Waiting on others"]],
                "Kind": ["select": ["name": "follow-up"]],
                "Deadline": ["date": ["start": dueISO]],
                "Deadline wording": ["rich_text": [["type": "text", "text": ["content": "Follow-up reminder (\(dateLabel))"]]]]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await followUpNotionSession.data(for: req)
    }

    func startLiveBrainHostPolling() {
        liveSessions.onSessionFinished = { [weak self] pageID in
            self?.pullSinglePageNow(pageID: pageID)
        }
        liveSessions.startPolling()
    }

    func pullSinglePageNow(pageID: String) {
        Task {
            let token = await Task.detached(priority: .utility) {
                V2Keychain.read(
                    service: V2Keychain.notionService,
                    account: V2Keychain.notionAccount
                )
            }.value
            guard let token, !token.isEmpty else { return }
            guard let store = try? await Task.detached(priority: .utility, operation: { try TaskStore.openLive() }).value else {
                return
            }
            _ = try? await notionSync.pullSinglePage(pageID, store: store, token: token)
            await MainActor.run {
                self.lastRevision = nil
            }
            await refreshAsync()
        }
    }

    /// Optimistically moves a task to `status` immediately on MainActor, then persists to SQLite in background.
    @discardableResult
    func move(id: String, to status: TodoStatus) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let pid = records[id]?.notionPageID
        let wasReviewOverlay = effectiveStatus(for: items[index]) == .agentReview
        if status == .agentReview {
            liveSessions.pinReview(pageID: pid, title: items[index].title)
        } else if wasReviewOverlay {
            liveSessions.clearReview(pageID: pid, reason: status == .archived ? "discarded" : status.rawValue)
        }
        if items[index].status == status {
            if wasReviewOverlay {
                dataVersion += 1
                return true
            }
            return false
        }
        let perfToken = V2Perf.shared.begin("StatusChange", event: "status.change")
        let previousItem = items[index]
        let previousRecord = records[id]
        guard let revision = previousItem.storeRevision else {
            _ = V2Perf.shared.end(perfToken, detail: "no_revision")
            return false
        }

        mutationNonce += 1
        let nonce = mutationNonce
        items[index].status = status
        records[id]?.input.status = status
        optimisticMutations[id] = (status, nonce)
        recomputeOptimisticOrderAndPriorities()
        dataVersion += 1
        _ = V2Perf.shared.end(perfToken, detail: status.rawValue)

        Task {
            do {
                try await worker.patchStatus(id: id, status: status, revision: revision)
                await MainActor.run {
                    if self.optimisticMutations[id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: id)
                    }
                    self.error = nil
                    self.lastRevision = nil
                }
                await refreshAsync()
            } catch {
                await MainActor.run {
                    if self.optimisticMutations[id]?.nonce == nonce {
                        self.optimisticMutations.removeValue(forKey: id)
                        if let rollbackIndex = self.items.firstIndex(where: { $0.id == id }) {
                            self.items[rollbackIndex] = previousItem
                        }
                        if let previousRecord {
                            self.records[id] = previousRecord
                        }
                        self.recomputeOptimisticOrderAndPriorities()
                        self.dataVersion += 1
                    }
                    self.error = "Couldn’t save your changes. \(V2PlainText.friendlyError(error))"
                }
            }
        }
        return true
    }

    func acceptDrop(_ ids: [String], to status: TodoStatus) -> Bool {
        guard ids.count == 1, let id = ids.first,
              let item = items.first(where: { $0.id == id }),
              effectiveStatus(for: item) != status else {
            return false
        }
        return move(id: id, to: status)
    }

    func isRevisionRequested(for item: TodoItem) -> Bool {
        revisionStore.isRevisionRequested(for: records[item.id]?.notionPageID)
    }

    func notionPageID(for item: TodoItem) -> String? {
        records[item.id]?.notionPageID
    }

    func notionPageURL(for item: TodoItem) -> URL? {
        records[item.id]?.notionPageURL.flatMap(TodoItem.webURL)
    }

    func kind(for item: TodoItem) -> TaskKind {
        records[item.id]?.input.kind ?? item.kind
    }

    func person(for item: TodoItem) -> String? {
        records[item.id]?.input.person
    }
}

enum V2FollowUpPreset: String, CaseIterable, Identifiable, Sendable {
    case tomorrow
    case threeBusinessDays
    case oneWeek
    case twoWeeks

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tomorrow: return "Tomorrow"
        case .threeBusinessDays: return "In 3 business days"
        case .oneWeek: return "In 1 week"
        case .twoWeeks: return "In 2 weeks"
        }
    }

    func targetDate(from now: Date = Date()) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let start = cal.startOfDay(for: now)
        switch self {
        case .tomorrow:
            return Self.addingBusinessDays(1, from: start, calendar: cal)
        case .threeBusinessDays:
            return Self.addingBusinessDays(3, from: start, calendar: cal)
        case .oneWeek:
            let raw = cal.date(byAdding: .day, value: 7, to: start) ?? start
            return Self.skipWeekend(raw, calendar: cal)
        case .twoWeeks:
            let raw = cal.date(byAdding: .day, value: 14, to: start) ?? start
            return Self.skipWeekend(raw, calendar: cal)
        }
    }

    private static func skipWeekend(_ date: Date, calendar: Calendar) -> Date {
        var cur = date
        while true {
            let wd = calendar.component(.weekday, from: cur)
            if wd != 1 && wd != 7 { return cur }
            cur = calendar.date(byAdding: .day, value: 1, to: cur) ?? cur
        }
    }

    private static func addingBusinessDays(_ count: Int, from start: Date, calendar: Calendar) -> Date {
        var cur = start
        var remaining = max(1, count)
        while remaining > 0 {
            cur = calendar.date(byAdding: .day, value: 1, to: cur) ?? cur
            let wd = calendar.component(.weekday, from: cur)
            if wd != 1 && wd != 7 {
                remaining -= 1
            }
        }
        return cur
    }

    private static let isoFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC") ?? .current
        f.dateFormat = "yyyy-MM-dd"
        return OSAllocatedUnfairLock(initialState: f)
    }()

    private static let shortLabelFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC") ?? .current
        f.dateFormat = "EEE d MMM"
        return OSAllocatedUnfairLock(initialState: f)
    }()

    static func isoDateString(_ date: Date) -> String {
        isoFormatterLock.withLock { $0.string(from: date) }
    }

    static func shortDisplayLabel(_ date: Date) -> String {
        shortLabelFormatterLock.withLock { $0.string(from: date) }
    }
}
#endif
