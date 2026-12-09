#if os(macOS)
import AppKit
import Foundation
import os
import Shared
import SwiftUI

/// Caches rendered SourceIcon images in memory so cards, rows, and filter menus never re-read
/// PNG artwork or redraw NSImages on every SwiftUI body pass.
@MainActor
final class V2SourceIconCache {
    static let shared = V2SourceIconCache()

    private struct CacheKey: Hashable {
        let icon: SourceIcon
        let sizeBucket: Int
    }

    private var images: [CacheKey: NSImage] = [:]

    private init() {}

    func menuImage(for icon: SourceIcon) -> NSImage? {
        image(for: icon, size: SourceIcon.pointSize)
    }

    func image(for icon: SourceIcon, size: CGFloat) -> NSImage? {
        let bucket = max(8, Int((size * 2).rounded()))
        let key = CacheKey(icon: icon, sizeBucket: bucket)
        if let cached = images[key] {
            V2Perf.shared.recordCache(name: "icon", hit: true)
            return cached
        }
        V2Perf.shared.recordCache(name: "icon", hit: false)
        let token = V2Perf.shared.begin("IconLoad", event: "icon.load")
        defer { _ = V2Perf.shared.end(token, detail: icon.rawValue) }

        guard let base = icon.menuImage else { return nil }
        let targetSize = NSSize(width: size, height: size)
        if abs(base.size.width - size) < 0.5 && abs(base.size.height - size) < 0.5 {
            images[key] = base
            return base
        }
        let resized = NSImage(size: targetSize, flipped: false) { bounds in
            base.draw(in: bounds)
            return true
        }
        resized.isTemplate = base.isTemplate
        images[key] = resized
        return resized
    }
}

/// Drop-in cached replacement for Shared's `SourceIconView` within TaskBoardV2.
struct V2SourceIconView: View {
    let icon: SourceIcon
    var size: CGFloat = SourceIcon.pointSize

    init(_ icon: SourceIcon, size: CGFloat = SourceIcon.pointSize) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        if let image = V2SourceIconCache.shared.image(for: icon, size: size) {
            Image(nsImage: image)
                .interpolation(.high)
                .accessibilityHidden(true)
        }
    }
}

/// Thread-safe cache for parsed proposed actions, draft presence flags, and action step classifications,
/// keyed by (task id, revision, content/channel fingerprint).
final class V2ActionParseCache: @unchecked Sendable {
    static let shared = V2ActionParseCache()

    private struct ParseKey: Hashable {
        let taskID: String
        let revision: Int
        let rawHash: Int
        let channelChoice: String
        let originRaw: String
        let urlString: String
        let hasSavedDraft: Bool
    }

    private struct ClassifyKey: Hashable {
        let taskID: String
        let revision: Int
        let rawHash: Int
        let metadataHash: Int
        let channelChoice: String
        let status: TodoStatus
        let isApproved: Bool
        let hasReceipt: Bool
        let messageCount: Int
        let agentName: String
    }

    private struct State {
        var parsed: [ParseKey: V2ParsedProposedAction?] = [:]
        var classified: [ClassifyKey: V2ActionClassification] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let maxEntries = 600

    private init() {}

    func parsedAction(for item: TodoItem, overrideRaw: String? = nil) -> V2ParsedProposedAction? {
        if let overrideRaw {
            return V2DraftParser.parseUncached(item: item, overrideRaw: overrideRaw)
        }
        let key = makeParseKey(for: item)
        if let cached = lock.withLock({ $0.parsed[key] }) {
            V2Perf.shared.recordCache(name: "parse", hit: true)
            return cached
        }
        V2Perf.shared.recordCache(name: "parse", hit: false)
        let computed = V2DraftParser.parseUncached(item: item, overrideRaw: nil)
        lock.withLock { state in
            if state.parsed.count >= maxEntries {
                state.parsed.removeAll(keepingCapacity: true)
            }
            state.parsed[key] = computed
        }
        return computed
    }

    func hasMessageDraft(for item: TodoItem) -> Bool {
        guard let parsed = parsedAction(for: item) else { return false }
        return parsed.kind.isMessageDraft
    }

    /// Background prewarming of parsed actions so card rendering and `draftsOnly` filtering
    /// hit the cache without adding latency to cold `model.refresh` or blocking MainActor.
    func prewarm(items: [TodoItem]) {
        for item in items {
            if Task.isCancelled { return }
            guard item.proposedAction != nil else { continue }
            let key = makeParseKey(for: item)
            let alreadyCached = lock.withLock { $0.parsed[key] != nil }
            if alreadyCached { continue }
            let computed = V2DraftParser.parseUncached(item: item, overrideRaw: nil)
            lock.withLock { state in
                if state.parsed.count >= maxEntries {
                    state.parsed.removeAll(keepingCapacity: true)
                }
                state.parsed[key] = computed
            }
        }
    }

    func classification(
        for item: TodoItem,
        record: TaskRecord?,
        parsed: V2ParsedProposedAction?,
        rawText: String?,
        agentName: String,
        messages: [V2RevisionMessage],
        sentReceipt: EmailDraftReceipt?
    ) -> V2ActionClassification {
        let effectiveRaw = rawText ?? item.proposedAction ?? ""
        var metaHasher = Hasher()
        metaHasher.combine(item.title)
        metaHasher.combine(item.notes ?? "")
        metaHasher.combine(record?.input.person ?? "")
        let key = ClassifyKey(
            taskID: item.id,
            revision: item.storeRevision ?? -1,
            rawHash: effectiveRaw.hashValue ^ (parsed?.kind.fingerprint ?? 0),
            metadataHash: metaHasher.finalize(),
            channelChoice: V2ChannelChoiceStore.choice(for: item.id)?.rawValue ?? "",
            status: item.status,
            isApproved: item.isApproved || record?.approvedAt != nil,
            hasReceipt: sentReceipt != nil || item.emailDraftState?.receipt != nil || record?.sentAt != nil,
            messageCount: messages.count,
            agentName: agentName
        )
        if let cached = lock.withLock({ $0.classified[key] }) {
            V2Perf.shared.recordCache(name: "classify", hit: true)
            return cached
        }
        V2Perf.shared.recordCache(name: "classify", hit: false)
        let computed = V2ActionClassifier.classifyUncached(
            item: item,
            record: record,
            parsed: parsed,
            rawText: rawText,
            agentName: agentName,
            messages: messages,
            sentReceipt: sentReceipt
        )
        lock.withLock { state in
            if state.classified.count >= maxEntries {
                state.classified.removeAll(keepingCapacity: true)
            }
            state.classified[key] = computed
        }
        return computed
    }

    func invalidate(taskID: String) {
        lock.withLock { state in
            state.parsed = state.parsed.filter { $0.key.taskID != taskID }
            state.classified = state.classified.filter { $0.key.taskID != taskID }
        }
    }

    func invalidateAll() {
        lock.withLock { state in
            state.parsed.removeAll()
            state.classified.removeAll()
        }
    }

    private func makeParseKey(for item: TodoItem) -> ParseKey {
        let raw = item.proposedAction ?? ""
        var hasher = Hasher()
        hasher.combine(raw)
        if let saved = item.emailDraftState?.draft {
            hasher.combine(saved.to)
            hasher.combine(saved.cc)
            hasher.combine(saved.bcc)
            hasher.combine(saved.subject)
            hasher.combine(saved.from)
            hasher.combine(saved.body)
        }
        return ParseKey(
            taskID: item.id,
            revision: item.storeRevision ?? -1,
            rawHash: hasher.finalize(),
            channelChoice: V2ChannelChoiceStore.choice(for: item.id)?.rawValue ?? "",
            originRaw: item.origin?.rawValue ?? (item.source ?? ""),
            urlString: item.urlString ?? "",
            hasSavedDraft: item.emailDraftState?.draft != nil && item.emailDraftState?.receipt == nil
        )
    }
}

/// Precomputed per-item derived data (priority scores, draft flag, folded searchable text)
/// computed off-main and reused across board filtering, sorting, and optimistic mutations.
struct V2ItemDerived: Sendable, Equatable {
    let id: String
    let updatedAt: Date?
    let score: Int
    let scoreWithoutPriority: Int
    let duePoints: Int
    let hasMessageDraft: Bool
    let searchableText: String
    let humanizedTitle: String
    let pickedUpLabel: String?
    let assignedAgent: String?
    let assignedEngine: String?
    let proposalPreview: String?
    let isProactiveProposal: Bool
}

/// Thread-safe cache for expensive per-item content derivations (`hasMessageDraft` via Shared's
/// `TaskPriority(item:)`, pre-folded searchable text, humanized title, pickup date, and agent assignment),
/// keyed by `(task id, updatedAt)`.
final class V2DerivedItemCache: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let taskID: String
        let updatedAt: Date?
    }

    private struct StaticEntry {
        let storeRevision: Int?
        let contentFingerprint: Int
        let hasMessageDraft: Bool
        let searchableText: String
        let humanizedTitle: String
        let pickedUpLabel: String?
        let assignedAgent: String?
        let assignedEngine: String?
        let proposalPreview: String?
        let isProactiveProposal: Bool
    }

    private struct State {
        var entries: [CacheKey: StaticEntry] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let maxEntries = 1000

    init() {}

    func derive(
        for item: TodoItem,
        record: TaskRecord? = nil,
        now: Date,
        calendar: Calendar
    ) -> (derived: V2ItemDerived, cacheHit: Bool) {
        let key = CacheKey(taskID: item.id, updatedAt: item.updatedAt)
        let fingerprint = Self.contentFingerprint(for: item, record: record)
        let due = V2PriorityEngine.duePoints(for: item, now: now, calendar: calendar)
        let statusPts = V2PriorityEngine.statusPoints(for: item.status)
        let kindPts = V2PriorityEngine.kindPoints(for: item.kind)
        let agePts = V2PriorityEngine.agePoints(for: item, now: now)
        let explicitPts = V2PriorityEngine.explicitPriorityPoints(for: item.priority)

        if let cached = lock.withLock({ $0.entries[key] }),
           cached.storeRevision == item.storeRevision,
           cached.contentFingerprint == fingerprint {
            V2Perf.shared.recordCache(name: "derived", hit: true)
            let scoreWithoutPriority = due + statusPts + kindPts + (cached.hasMessageDraft ? 30 : 0) + agePts
            let score = explicitPts + scoreWithoutPriority
            return (
                V2ItemDerived(
                    id: item.id,
                    updatedAt: item.updatedAt,
                    score: score,
                    scoreWithoutPriority: scoreWithoutPriority,
                    duePoints: due,
                    hasMessageDraft: cached.hasMessageDraft,
                    searchableText: cached.searchableText,
                    humanizedTitle: cached.humanizedTitle,
                    pickedUpLabel: cached.pickedUpLabel,
                    assignedAgent: cached.assignedAgent,
                    assignedEngine: cached.assignedEngine,
                    proposalPreview: cached.proposalPreview,
                    isProactiveProposal: cached.isProactiveProposal
                ),
                true
            )
        }

        V2Perf.shared.recordCache(name: "derived", hit: false)
        // Call Shared's TaskPriority(item:) and card display parsers ONCE off-main per uncached item.
        let tp = TaskPriority(item: item, now: now, calendar: calendar)
        let score = tp.score
        let scoreWithoutPriority = score - explicitPts
        let nonDraftWithoutPriority = due + statusPts + kindPts + agePts
        let hasMessageDraft = (scoreWithoutPriority - nonDraftWithoutPriority) >= 30
        let searchableText = V2PriorityEngine.searchableText(for: item)
        let humanizedTitle = V2PlainText.humanize(item.title)
        let pickedUpLabel = V2TextHelpers.firstPickedUpLabel(item: item, record: record)
        let assigned = V2Assignment.parse(item: item)
        let proposal = V2ProposalSummaryExtractor.cardSummary(for: item)

        let entry = StaticEntry(
            storeRevision: item.storeRevision,
            contentFingerprint: fingerprint,
            hasMessageDraft: hasMessageDraft,
            searchableText: searchableText,
            humanizedTitle: humanizedTitle,
            pickedUpLabel: pickedUpLabel,
            assignedAgent: assigned?.agent,
            assignedEngine: assigned?.engine,
            proposalPreview: proposal.preview,
            isProactiveProposal: proposal.isProactive
        )
        lock.withLock { state in
            if state.entries.count >= maxEntries {
                state.entries.removeAll(keepingCapacity: true)
            }
            state.entries[key] = entry
        }

        return (
            V2ItemDerived(
                id: item.id,
                updatedAt: item.updatedAt,
                score: score,
                scoreWithoutPriority: scoreWithoutPriority,
                duePoints: due,
                hasMessageDraft: hasMessageDraft,
                searchableText: searchableText,
                humanizedTitle: humanizedTitle,
                pickedUpLabel: pickedUpLabel,
                assignedAgent: assigned?.agent,
                assignedEngine: assigned?.engine,
                proposalPreview: proposal.preview,
                isProactiveProposal: proposal.isProactive
            ),
            false
        )
    }

    private static func contentFingerprint(for item: TodoItem, record: TaskRecord?) -> Int {
        var hasher = Hasher()
        hasher.combine(item.title)
        hasher.combine(item.client)
        hasher.combine(item.source)
        hasher.combine(item.notes)
        hasher.combine(item.proposedAction)
        hasher.combine(item.origin)
        hasher.combine(item.urlString)
        hasher.combine(record?.importID)
        hasher.combine(record?.createdAt)
        return hasher.finalize()
    }
}

/// Pure priority scoring, ordering, and search-folding helpers matching Shared's `TaskPriority`
/// semantics identically while avoiding repeated `ProposedAction.parse` / `hasMessageDraft` work.
enum V2PriorityEngine {
    static let dueTodayPoints = 200
    static let dueWithinWeekPoints = 40

    struct PriorityInputItem: Equatable, Sendable {
        let id: String
        let status: TodoStatus
        let priority: TodoPriority?
        let score: Int
        let scoreWithoutPriority: Int
        let duePoints: Int
        let due: Date?
        let updatedAt: Date?
        let hasMessageDraft: Bool
    }

    static func duePoints(for item: TodoItem, now: Date, calendar: Calendar) -> Int {
        guard let date = item.due else { return 0 }
        let sameDay = calendar.isDate(date, inSameDayAs: now)
        if date < now && !(item.hasDateOnlyDue && sameDay) {
            return 250
        }
        if sameDay { return dueTodayPoints }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 48 * 3600 { return 120 }
        if seconds <= 7 * 86_400 { return dueWithinWeekPoints }
        return 0
    }

    static func explicitPriorityPoints(for priority: TodoPriority?) -> Int {
        switch priority {
        case .high: return 300
        case .medium: return 150
        case .low: return 50
        case nil: return 100
        }
    }

    static func statusPoints(for status: TodoStatus) -> Int {
        switch status {
        case .needsMe: return 80
        case .agentReview: return 75
        case .inProgress: return 60
        case .waiting: return 10
        case .scheduled, .backlog, .done, .archived: return 0
        }
    }

    static func kindPoints(for kind: TaskKind) -> Int {
        switch kind {
        case .alert: return 70
        case .followUp: return 20
        case .task, .reminder: return 0
        }
    }

    static func agePoints(for item: TodoItem, now: Date) -> Int {
        let days = item.createdAt.map { now.timeIntervalSince($0) / 86_400 } ?? 0
        return Int(min(max(days, 0), 14)) * 3
    }

    static func foldForSearch(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    static func searchableText(for item: TodoItem) -> String {
        var parts: [String] = []
        parts.reserveCapacity(5)
        parts.append(item.title)
        if let client = item.client, !client.isEmpty { parts.append(client) }
        if let source = item.source, !source.isEmpty { parts.append(source) }
        if let notes = item.notes, !notes.isEmpty { parts.append(notes) }
        if let action = item.proposedAction, !action.isEmpty { parts.append(action) }
        return foldForSearch(parts.joined(separator: "\u{1F}"))
    }

    static func isOrderedBefore(
        _ lhs: TodoItem,
        score lhsScore: Int,
        _ rhs: TodoItem,
        score rhsScore: Int
    ) -> Bool {
        if lhsScore != rhsScore { return lhsScore > rhsScore }
        let leftDue = lhs.due ?? .distantFuture
        let rightDue = rhs.due ?? .distantFuture
        if leftDue != rightDue { return leftDue < rightDue }
        let leftUpdated = lhs.updatedAt ?? .distantPast
        let rightUpdated = rhs.updatedAt ?? .distantPast
        if leftUpdated != rightUpdated { return leftUpdated > rightUpdated }
        return lhs.id < rhs.id
    }

    /// Produces the exact `TaskPriority.sorted` order and `TaskPriority.effectivePriorities` map
    /// using precomputed per-item derived data (zero body parsing).
    static func computePrioritiesAndSorted(
        items: [TodoItem],
        derivedByID: [String: V2ItemDerived]
    ) -> (sortedItems: [TodoItem], effectivePriorities: [String: TodoPriority]) {
        let sortedItems = items.sorted { lhs, rhs in
            let lScore = derivedByID[lhs.id]?.score ?? 0
            let rScore = derivedByID[rhs.id]?.score ?? 0
            return isOrderedBefore(lhs, score: lScore, rhs, score: rScore)
        }

        let open = items.filter { $0.status != .done && $0.status != .archived }
        let ranked = open.sorted { lhs, rhs in
            let lScore = derivedByID[lhs.id]?.scoreWithoutPriority ?? 0
            let rScore = derivedByID[rhs.id]?.scoreWithoutPriority ?? 0
            return isOrderedBefore(lhs, score: lScore, rhs, score: rScore)
        }

        let highCount = max(1, Int((Double(ranked.count) * 0.20).rounded()))
        var priorities: [String: TodoPriority] = [:]
        priorities.reserveCapacity(items.count)
        for (index, item) in ranked.enumerated() {
            let derived = derivedByID[item.id]
            let due = derived?.duePoints ?? 0
            if let explicit = item.priority {
                priorities[item.id] = explicit
            } else if index < highCount || due >= dueTodayPoints {
                priorities[item.id] = .high
            } else if due >= dueWithinWeekPoints || (item.status == .needsMe && (derived?.hasMessageDraft ?? false)) {
                priorities[item.id] = .medium
            } else {
                priorities[item.id] = .low
            }
        }
        for item in items where item.status == .done || item.status == .archived {
            priorities[item.id] = item.priority
        }
        return (sortedItems, priorities)
    }

    /// Fast O(N) integer-only recomputation used on optimistic MainActor mutations (status move/rollback)
    /// reusing the already-cached `hasMessageDraft` and `searchableText` without touching body parsing.
    static func recomputeFromCachedDerived(
        items: [TodoItem],
        existingDerived: [String: V2ItemDerived],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (sortedItems: [TodoItem], effectivePriorities: [String: TodoPriority], derivedByID: [String: V2ItemDerived]) {
        var nextDerived: [String: V2ItemDerived] = [:]
        nextDerived.reserveCapacity(items.count)

        for item in items {
            let due = duePoints(for: item, now: now, calendar: calendar)
            let statusPts = statusPoints(for: item.status)
            let kindPts = kindPoints(for: item.kind)
            let agePts = agePoints(for: item, now: now)
            let explicitPts = explicitPriorityPoints(for: item.priority)

            if let existing = existingDerived[item.id] {
                let scoreWithoutPriority = due + statusPts + kindPts + (existing.hasMessageDraft ? 30 : 0) + agePts
                let score = explicitPts + scoreWithoutPriority
                nextDerived[item.id] = V2ItemDerived(
                    id: item.id,
                    updatedAt: item.updatedAt,
                    score: score,
                    scoreWithoutPriority: scoreWithoutPriority,
                    duePoints: due,
                    hasMessageDraft: existing.hasMessageDraft,
                    searchableText: existing.searchableText,
                    humanizedTitle: existing.humanizedTitle,
                    pickedUpLabel: existing.pickedUpLabel,
                    assignedAgent: existing.assignedAgent,
                    assignedEngine: existing.assignedEngine,
                    proposalPreview: existing.proposalPreview,
                    isProactiveProposal: existing.isProactiveProposal
                )
            } else {
                let tp = TaskPriority(item: item, now: now, calendar: calendar)
                let score = tp.score
                let scoreWithoutPriority = score - explicitPts
                let nonDraft = due + statusPts + kindPts + agePts
                let hasDraft = (scoreWithoutPriority - nonDraft) >= 30
                let assigned = V2Assignment.parse(item: item)
                let proposal = V2ProposalSummaryExtractor.cardSummary(for: item)
                nextDerived[item.id] = V2ItemDerived(
                    id: item.id,
                    updatedAt: item.updatedAt,
                    score: score,
                    scoreWithoutPriority: scoreWithoutPriority,
                    duePoints: due,
                    hasMessageDraft: hasDraft,
                    searchableText: searchableText(for: item),
                    humanizedTitle: V2PlainText.humanize(item.title),
                    pickedUpLabel: V2TextHelpers.firstPickedUpLabel(item: item, record: nil),
                    assignedAgent: assigned?.agent,
                    assignedEngine: assigned?.engine,
                    proposalPreview: proposal.preview,
                    isProactiveProposal: proposal.isProactive
                )
            }
        }

        let (sortedItems, effectivePriorities) = computePrioritiesAndSorted(items: items, derivedByID: nextDerived)
        return (sortedItems, effectivePriorities, nextDerived)
    }
}
#endif
