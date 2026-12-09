#if os(macOS)
import AppKit
import Foundation
import Observation
import Shared
import SwiftUI

// MARK: - Signal Models (from Brain host `brain sessions live --json`)

struct V2AgentCardSignal: Codable, Equatable, Sendable {
    let id: String
    let pageID: String
    let kind: String
    let title: String
    let agentName: String
    let headline: String
    let detail: String
    let ts: String
    let sid: String

    enum CodingKeys: String, CodingKey {
        case id
        case pageID = "page_id"
        case kind, title
        case agentName = "agent_name"
        case headline, detail, ts, sid
    }

    var notificationKind: V2NotificationKind {
        switch kind.lowercased() {
        case "stuck": return .stuck
        case "needs_input": return .needsInput
        case "moved_to_review": return .movedToReview
        case "reconciled": return .reconciled
        default: return .agentMessage
        }
    }

    var friendlyAgent: String {
        V2PlainText.friendlyAgentName(agentName.isEmpty ? "Chief of Staff" : agentName)
    }

    var date: Date? {
        V2LiveSessionsStore.parseISO(ts)
    }
}

enum V2NotificationKind: String, CaseIterable, Equatable, Sendable {
    case stuck
    case needsInput = "needs_input"
    case movedToReview = "moved_to_review"
    case agentMessage = "agent_message"
    case reconciled

    var isUrgent: Bool {
        self == .stuck || self == .needsInput
    }

    var priorityRank: Int {
        switch self {
        case .stuck: return 0
        case .needsInput: return 1
        case .movedToReview: return 2
        case .agentMessage: return 3
        case .reconciled: return 4
        }
    }

    var accentColor: Color {
        switch self {
        case .stuck: return V2Theme.dangerRed
        case .needsInput: return V2Theme.revisionOrange
        case .movedToReview: return V2Theme.statusColor(.agentReview)
        case .agentMessage: return V2Theme.focusBlue
        case .reconciled: return V2Theme.doneGreen
        }
    }

    var iconName: String {
        switch self {
        case .stuck: return "exclamationmark.triangle.fill"
        case .needsInput: return "questionmark.bubble.fill"
        case .movedToReview: return "sparkles"
        case .agentMessage: return "bubble.left.fill"
        case .reconciled: return "checkmark.seal.fill"
        }
    }

    var shortLabel: String {
        switch self {
        case .stuck: return "Agent stuck"
        case .needsInput: return "Needs your input"
        case .movedToReview: return "Moved to Agent review"
        case .agentMessage: return "Agent message"
        case .reconciled: return "Auto-updated"
        }
    }
}

enum V2NotificationFilterTab: String, CaseIterable, Identifiable {
    case all
    case needsAttention
    case updates

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "All"
        case .needsAttention: return "Needs attention"
        case .updates: return "Updates"
        }
    }
}

struct V2BoardNotification: Identifiable, Equatable, Sendable {
    let id: String
    let pageID: String
    let taskID: String?
    let taskTitle: String
    let agentName: String
    let kind: V2NotificationKind
    let headline: String
    let detail: String
    let timestamp: Date?
    let tsRaw: String
    let sid: String?
    var isUnread: Bool

    var relativeTimeLabel: String {
        guard let date = timestamp else { return "" }
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        let days = Int(seconds / 86400)
        if days == 1 { return "Yesterday" }
        if days < 7 { return "\(days)d ago" }
        return V2ConnectionsHelper.localDateTime(date)
    }

    var compactAgeLabel: String {
        guard let date = timestamp else { return "" }
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86400))d"
    }
}

// MARK: - Notification Center Store

@MainActor
@Observable
final class V2NotificationCenterStore {
    static let shared = V2NotificationCenterStore()

    private(set) var notifications: [V2BoardNotification] = []
    private(set) var signalByPageID: [String: V2AgentCardSignal] = [:]
    private(set) var notificationByPageID: [String: V2BoardNotification] = [:]
    private(set) var latestLiveAlert: V2BoardNotification? = nil
    private(set) var retryingPageIDs: Set<String> = []
    private(set) var version: Int = 0

    private let persistenceURL: URL
    private var seenIDs: Set<String> = []
    private var seenAtByID: [String: TimeInterval] = [:]
    private var dismissedSignalIDs: Set<String> = []
    private var dismissedAtByID: [String: TimeInterval] = [:]
    private var knownSignalIDs: Set<String> = []
    private var hasBootstrappedSignals = false
    private var alertDismissTask: Task<Void, Never>?
    private static let seenDiskQueue = DispatchQueue(label: "dev.taskboard.app.notifications-save", qos: .utility)

    private struct PersistedSeenState: Codable {
        let seenIDs: [String]
        let dismissedIDs: [String]
        let seenAt: [String: TimeInterval]?
        let dismissedAt: [String: TimeInterval]?

        enum CodingKeys: String, CodingKey {
            case seenIDs = "seen_ids"
            case dismissedIDs = "dismissed_ids"
            case seenAt = "seen_at"
            case dismissedAt = "dismissed_at"
        }
    }

    nonisolated static var defaultPersistenceURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TaskOS/taskboard-v2-notifications-seen.json")
    }

    init(persistenceURL: URL? = nil) {
        self.persistenceURL = persistenceURL ?? Self.defaultPersistenceURL
        loadSeenState()
    }

    var unreadCount: Int {
        notifications.reduce(0) { $0 + ($1.isUnread ? 1 : 0) }
    }

    var urgentUnreadCount: Int {
        notifications.reduce(0) { $0 + ($1.isUnread && $1.kind.isUrgent ? 1 : 0) }
    }

    var urgentCount: Int {
        notifications.reduce(0) { $0 + ($1.kind.isUrgent ? 1 : 0) }
    }

    func filteredNotifications(for tab: V2NotificationFilterTab) -> [V2BoardNotification] {
        switch tab {
        case .all:
            return notifications
        case .needsAttention:
            return notifications.filter { $0.kind.isUrgent }
        case .updates:
            return notifications.filter { !$0.kind.isUrgent }
        }
    }

    func signal(forPageID pageID: String?) -> V2AgentCardSignal? {
        guard let key = Self.norm(pageID) else { return nil }
        return signalByPageID[key]
    }

    func notification(forPageID pageID: String?) -> V2BoardNotification? {
        guard let key = Self.norm(pageID) else { return nil }
        return notificationByPageID[key]
    }

    func hasUnread(forPageID pageID: String?) -> Bool {
        guard let key = Self.norm(pageID) else { return false }
        return notificationByPageID[key]?.isUnread == true
    }

    func isRetrying(pageID: String?) -> Bool {
        guard let key = Self.norm(pageID) else { return false }
        return retryingPageIDs.contains(key)
    }

    /// Rebuilds the unified notification feed & per-card signal map from live Brain host signals,
    /// Agent review queue, reconcile highlights, and local SQLite items.
    func sync(
        signals: [String: V2AgentCardSignal],
        reviewItems: [String: V2AgentReviewItem],
        highlights: [String: V2ReconcileHighlight],
        items: [TodoItem],
        records: [String: TaskRecord],
        activePageIDs: Set<String>
    ) {
        var openItemByPage: [String: TodoItem] = [:]
        var closedPageIDs: Set<String> = []
        for item in items {
            guard let pid = Self.norm(records[item.id]?.notionPageID) else { continue }
            if item.status == .done || item.status == .archived {
                closedPageIDs.insert(pid)
            } else {
                openItemByPage[pid] = item
            }
        }

        var nextSignals: [String: V2AgentCardSignal] = [:]
        var nextByPage: [String: V2BoardNotification] = [:]
        var feed: [V2BoardNotification] = []

        // 1. Primary Brain host signals (stuck, needs_input, moved_to_review, agent_message)
        for (rawKey, sig) in signals {
            guard let key = Self.norm(rawKey) else { continue }
            if closedPageIDs.contains(key) { continue }
            if dismissedSignalIDs.contains(sig.id) { continue }
            let kind = sig.notificationKind
            // Never show a stale "stuck" badge while an agent is actively running/queued on that card
            if activePageIDs.contains(key) && kind == .stuck { continue }

            nextSignals[key] = sig
            let matchedItem = openItemByPage[key]
            let title = matchedItem?.title ?? (sig.title.isEmpty ? "Task update" : sig.title)
            let note = V2BoardNotification(
                id: sig.id,
                pageID: key,
                taskID: matchedItem?.id,
                taskTitle: title,
                agentName: sig.friendlyAgent,
                kind: kind,
                headline: sig.headline.isEmpty ? kind.shortLabel : sig.headline,
                detail: sig.detail,
                timestamp: sig.date,
                tsRaw: sig.ts,
                sid: sig.sid.isEmpty ? nil : sig.sid,
                isUnread: !seenIDs.contains(sig.id)
            )
            nextByPage[key] = note
            feed.append(note)
        }

        // 2. Any Agent review items not already represented by a signal
        for (rawKey, review) in reviewItems {
            guard let key = Self.norm(rawKey) else { continue }
            if closedPageIDs.contains(key) || activePageIDs.contains(key) { continue }
            if nextByPage[key] != nil { continue }
            let id = "moved_to_review:\(key):\(review.completedAt)"
            if dismissedSignalIDs.contains(id) { continue }

            let detail = review.summaryPoints.first
                ?? "\(review.friendlyAgent) finished and moved this card to Agent review."
            let synth = V2AgentCardSignal(
                id: id,
                pageID: key,
                kind: "moved_to_review",
                title: review.title,
                agentName: review.friendlyAgent,
                headline: "Moved to Agent review",
                detail: detail,
                ts: review.completedAt,
                sid: review.sid
            )
            nextSignals[key] = synth
            let matchedItem = openItemByPage[key]
            let note = V2BoardNotification(
                id: id,
                pageID: key,
                taskID: matchedItem?.id,
                taskTitle: matchedItem?.title ?? review.title,
                agentName: review.friendlyAgent,
                kind: .movedToReview,
                headline: "Moved to Agent review",
                detail: detail,
                timestamp: V2LiveSessionsStore.parseISO(review.completedAt),
                tsRaw: review.completedAt,
                sid: review.sid.isEmpty ? nil : review.sid,
                isUnread: !seenIDs.contains(id)
            )
            nextByPage[key] = note
            feed.append(note)
        }

        // 3. Bridge auto-detected reconcile highlights into the unified Notification Center feed
        for (rawKey, hl) in highlights {
            guard let key = Self.norm(rawKey), let matchedItem = openItemByPage[key] else { continue }
            let id = "reconciled:\(key):\(hl.updatedAt)"
            if dismissedSignalIDs.contains(id) { continue }
            let note = V2BoardNotification(
                id: id,
                pageID: key,
                taskID: matchedItem.id,
                taskTitle: matchedItem.title,
                agentName: "Task OS",
                kind: .reconciled,
                headline: hl.bannerTitle,
                detail: hl.summary,
                timestamp: V2LiveSessionsStore.parseISO(hl.updatedAt),
                tsRaw: hl.updatedAt,
                sid: nil,
                isUnread: !seenIDs.contains(id)
            )
            feed.append(note)
            if nextByPage[key] == nil {
                nextByPage[key] = note
            }
        }

        // Sort: unread first, urgent before updates, newest first
        feed.sort { lhs, rhs in
            if lhs.isUnread != rhs.isUnread {
                return lhs.isUnread && !rhs.isUnread
            }
            if lhs.kind.isUrgent != rhs.kind.isUrgent {
                return lhs.kind.isUrgent && !rhs.kind.isUrgent
            }
            let lt = lhs.timestamp?.timeIntervalSince1970 ?? 0
            let rt = rhs.timestamp?.timeIntervalSince1970 ?? 0
            if lt != rt { return lt > rt }
            if lhs.kind.priorityRank != rhs.kind.priorityRank {
                return lhs.kind.priorityRank < rhs.kind.priorityRank
            }
            return lhs.taskTitle.localizedStandardCompare(rhs.taskTitle) == .orderedAscending
        }

        // Detect brand-new live alerts (never fire a storm of startup toasts on initial load)
        let currentIDs = Set(feed.map(\.id))
        if !hasBootstrappedSignals {
            if !signals.isEmpty || !reviewItems.isEmpty || !items.isEmpty {
                knownSignalIDs = currentIDs
                hasBootstrappedSignals = true
            }
        } else {
            let brandNew = feed.filter { $0.isUnread && !knownSignalIDs.contains($0.id) && $0.kind != .reconciled }
            knownSignalIDs.formUnion(currentIDs)
            if let topNew = brandNew.min(by: { lhs, rhs in
                if lhs.kind.priorityRank != rhs.kind.priorityRank {
                    return lhs.kind.priorityRank < rhs.kind.priorityRank
                }
                return (lhs.timestamp?.timeIntervalSince1970 ?? 0) > (rhs.timestamp?.timeIntervalSince1970 ?? 0)
            }) {
                presentLiveAlert(topNew)
            }
        }

        if notifications != feed || signalByPageID != nextSignals || notificationByPageID != nextByPage {
            notifications = feed
            signalByPageID = nextSignals
            notificationByPageID = nextByPage
            version += 1
        }
    }

    func presentLiveAlert(_ notification: V2BoardNotification) {
        alertDismissTask?.cancel()
        latestLiveAlert = notification
        alertDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled else { return }
            if self?.latestLiveAlert?.id == notification.id {
                withAnimation(V2Theme.snappy) {
                    self?.latestLiveAlert = nil
                }
            }
        }
    }

    func dismissLiveAlert() {
        alertDismissTask?.cancel()
        alertDismissTask = nil
        latestLiveAlert = nil
    }

    func markRead(notificationID: String) {
        guard !seenIDs.contains(notificationID) else { return }
        seenIDs.insert(notificationID)
        var changed = false
        for i in notifications.indices where notifications[i].id == notificationID {
            if notifications[i].isUnread {
                notifications[i].isUnread = false
                changed = true
            }
        }
        for (k, var note) in notificationByPageID where note.id == notificationID {
            if note.isUnread {
                note.isUnread = false
                notificationByPageID[k] = note
                changed = true
            }
        }
        if latestLiveAlert?.id == notificationID {
            dismissLiveAlert()
        }
        saveSeenState()
        if changed {
            version += 1
        }
    }

    func markRead(pageID: String?) {
        guard let key = Self.norm(pageID) else { return }
        var changed = false
        for i in notifications.indices where notifications[i].pageID == key {
            seenIDs.insert(notifications[i].id)
            if notifications[i].isUnread {
                notifications[i].isUnread = false
                changed = true
            }
        }
        if var note = notificationByPageID[key] {
            seenIDs.insert(note.id)
            if note.isUnread {
                note.isUnread = false
                notificationByPageID[key] = note
                changed = true
            }
        }
        if latestLiveAlert?.pageID == key {
            dismissLiveAlert()
        }
        if changed {
            saveSeenState()
            version += 1
        }
    }

    func markAllRead() {
        var changed = false
        for i in notifications.indices {
            seenIDs.insert(notifications[i].id)
            if notifications[i].isUnread {
                notifications[i].isUnread = false
                changed = true
            }
        }
        for (k, var note) in notificationByPageID {
            seenIDs.insert(note.id)
            if note.isUnread {
                note.isUnread = false
                notificationByPageID[k] = note
                changed = true
            }
        }
        dismissLiveAlert()
        if changed {
            saveSeenState()
            version += 1
        }
    }

    func dismissSignal(pageID: String?) {
        guard let key = Self.norm(pageID) else { return }
        var changed = false
        if let sig = signalByPageID.removeValue(forKey: key) {
            dismissedSignalIDs.insert(sig.id)
            seenIDs.insert(sig.id)
            changed = true
        }
        let beforeCount = notifications.count
        for note in notifications where note.pageID == key && note.kind != .reconciled {
            dismissedSignalIDs.insert(note.id)
            seenIDs.insert(note.id)
        }
        notifications.removeAll { $0.pageID == key && $0.kind != .reconciled }
        if notifications.count != beforeCount {
            changed = true
        }
        if notificationByPageID[key]?.kind != .reconciled {
            notificationByPageID.removeValue(forKey: key)
        }
        if latestLiveAlert?.pageID == key {
            dismissLiveAlert()
        }
        if changed {
            saveSeenState()
            version += 1
        }
    }

    /// Triggers a targeted retry on Brain host (`brain sessions retry <page_id>`) for a stuck card.
    func retryStuckAgent(pageID: String, onResult: @escaping @MainActor (Bool, String) -> Void) {
        guard let key = Self.norm(pageID), !retryingPageIDs.contains(key) else { return }
        retryingPageIDs.insert(key)
        version += 1

        Task { @MainActor [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                V2LiveSessionsStore.retrySessionOnBrainHost(pageID: key)
            }.value
            guard let self else { return }
            self.retryingPageIDs.remove(key)
            if outcome.ok {
                self.dismissSignal(pageID: key)
                V2LiveSessionsStore.shared.triggerImmediatePoll()
            } else {
                self.version += 1
            }
            onResult(outcome.ok, outcome.message)
        }
    }

    private func loadSeenState() {
        guard let data = try? Data(contentsOf: persistenceURL),
              let saved = try? JSONDecoder().decode(PersistedSeenState.self, from: data) else {
            return
        }
        let now = Date().timeIntervalSince1970
        if let map = saved.seenAt {
            seenAtByID = map
        } else {
            seenAtByID = Dictionary(uniqueKeysWithValues: saved.seenIDs.map { ($0, now) })
        }
        if let map = saved.dismissedAt {
            dismissedAtByID = map
        } else {
            dismissedAtByID = Dictionary(uniqueKeysWithValues: saved.dismissedIDs.map { ($0, now) })
        }
        seenIDs = Set(saved.seenIDs).union(seenAtByID.keys)
        dismissedSignalIDs = Set(saved.dismissedIDs).union(dismissedAtByID.keys)
    }

    private func saveSeenState() {
        let now = Date().timeIntervalSince1970
        for id in seenIDs where seenAtByID[id] == nil {
            seenAtByID[id] = now
        }
        for id in dismissedSignalIDs where dismissedAtByID[id] == nil {
            dismissedAtByID[id] = now
        }

        // Trim oldest-first (by timestamp descending) both in memory and on disk — never alphabetically!
        let cappedSeenPairs = seenAtByID
            .sorted { $0.value > $1.value }
            .prefix(600)
        seenAtByID = Dictionary(uniqueKeysWithValues: cappedSeenPairs.map { ($0.key, $0.value) })
        seenIDs = Set(seenAtByID.keys)

        let cappedDismissedPairs = dismissedAtByID
            .sorted { $0.value > $1.value }
            .prefix(400)
        dismissedAtByID = Dictionary(uniqueKeysWithValues: cappedDismissedPairs.map { ($0.key, $0.value) })
        dismissedSignalIDs = Set(dismissedAtByID.keys)

        if knownSignalIDs.count > 1000 {
            knownSignalIDs = Set(notifications.map(\.id)).union(signalByPageID.values.map(\.id))
        }

        let payload = PersistedSeenState(
            seenIDs: Array(seenAtByID.keys),
            dismissedIDs: Array(dismissedAtByID.keys),
            seenAt: seenAtByID,
            dismissedAt: dismissedAtByID
        )
        let targetURL = persistenceURL
        Self.seenDiskQueue.async {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: targetURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        }
    }

    nonisolated static func norm(_ pageID: String?) -> String? {
        guard let raw = pageID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }
}

// MARK: - Card Border Accent Helper

enum V2CardSignalStyling {
    static func border(
        signal: V2AgentCardSignal?,
        isUnread: Bool,
        isSelected: Bool,
        hovered: Bool
    ) -> (color: Color, lineWidth: CGFloat) {
        if isSelected {
            return (V2Theme.focusBlue, 1.5)
        }
        if let signal {
            let kind = signal.notificationKind
            if kind == .stuck || kind == .needsInput {
                return (hovered ? V2Theme.borderStrong : kind.accentColor.opacity(isUnread ? 0.48 : 0.30), isUnread ? 1.2 : 1.0)
            }
        }
        return (hovered ? V2Theme.borderStrong : V2Theme.border, 1.0)
    }
}

// MARK: - Inline Kanban Card Signal Strip (Soft semantic tinted box, 2-line readable)

struct V2CardSignalStrip: View {
    let signal: V2AgentCardSignal
    let isUnread: Bool
    var compact: Bool = true

    var body: some View {
        let kind = signal.notificationKind
        let accent = kind.accentColor
        let ageLabel: String = {
            guard let date = signal.date else { return "" }
            let s = max(0, Date().timeIntervalSince(date))
            if s < 60 { return "now" }
            if s < 3600 { return "\(Int(s / 60))m" }
            if s < 86400 { return "\(Int(s / 3600))h" }
            return "\(Int(s / 86400))d"
        }()
        let headline = V2PlainText.humanize(signal.headline.isEmpty ? kind.shortLabel : signal.headline)
        let detail = signal.detail.isEmpty ? "" : V2PlainText.humanize(signal.detail)

        VStack(alignment: .leading, spacing: 3.5) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: kind.iconName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.top, 1.5)
                Text(headline)
                    .font(.system(size: 11.8, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !ageLabel.isEmpty {
                    Text(ageLabel)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(accent.opacity(0.85))
                        .padding(.top, 1)
                        .fixedSize()
                }
            }

            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11.2, weight: .regular))
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 1)
        )
        .help(detail.isEmpty ? headline : "\(headline): \(detail)")
    }
}

// MARK: - Detail / Right Pane Signal Banner

struct V2AgentSignalBanner: View {
    let signal: V2AgentCardSignal
    var compact: Bool = false
    var isRetrying: Bool = false
    var onRetry: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        let kind = signal.notificationKind
        let accent = kind.accentColor

        HStack(alignment: .top, spacing: 9) {
            Image(systemName: kind.iconName)
                .font(.system(size: compact ? 13 : 14.5, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 1.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    Text(V2PlainText.humanize(signal.headline.isEmpty ? kind.shortLabel : signal.headline))
                        .font(.system(size: compact ? 12.2 : 13.2, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(signal.friendlyAgent)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(accent.opacity(0.36), lineWidth: 1))
                        .fixedSize()
                    Spacer(minLength: 4)
                    if let onDismiss {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss alert")
                    }
                }

                if !signal.detail.isEmpty {
                    Text(V2PlainText.humanize(signal.detail))
                        .font(compact ? V2Theme.micro : V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if kind == .stuck, let onRetry {
                    HStack(spacing: 8) {
                        Button {
                            onRetry()
                        } label: {
                            HStack(spacing: 5) {
                                if isRetrying {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                Text(isRetrying ? "Retrying on Brain host..." : "Retry agent")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(V2Theme.primaryForeground)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accent, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isRetrying)

                        Text("Re-dispatches on a healthy local agent engine")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(1)
                    }
                    .padding(.top, 2)
                } else if kind == .needsInput {
                    Text("Reply in the chat below to answer and unblock this agent.")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(accent)
                        .padding(.top, 1)
                }
            }
        }
        .padding(.horizontal, compact ? 12 : 14)
        .padding(.vertical, compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(0.34), lineWidth: 1)
        )
    }
}

// MARK: - Header Bell Button + Popover Notification Center

struct V2NotificationBellButton: View {
    let store: V2NotificationCenterStore
    let onSelectNotification: (V2BoardNotification) -> Void
    let onRetryNotification: (V2BoardNotification) -> Void

    @State private var showPopover = false
    @State private var hovered = false

    var body: some View {
        let unread = store.unreadCount
        let hasUrgentUnread = store.urgentUnreadCount > 0
        let badgeColor: Color = hasUrgentUnread ? V2Theme.dangerRed : V2Theme.focusBlue

        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: unread > 0 ? "bell.badge" : "bell")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(
                        hasUrgentUnread
                            ? V2Theme.dangerRed
                            : (unread > 0 || hovered || showPopover ? V2Theme.textPrimary : V2Theme.textSecondary)
                    )
                    .symbolRenderingMode(.hierarchical)

                if unread > 0 {
                    Text("\(min(unread, 99))\(unread > 99 ? "+" : "")")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(badgeColor, in: Capsule())
                }
            }
            .frame(height: 30)
            .padding(.horizontal, unread > 0 ? 9 : 8.5)
            .background(
                (hovered || showPopover) ? V2Theme.surfaceRaised : V2Theme.surface,
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    hasUrgentUnread ? V2Theme.dangerRed.opacity(0.40) : V2Theme.border,
                    lineWidth: 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .help(unread > 0 ? "\(unread) unread agent update\(unread == 1 ? "" : "s")" : "Agent activity & alerts")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            V2NotificationPopover(
                store: store,
                onSelect: { note in
                    showPopover = false
                    onSelectNotification(note)
                },
                onRetry: { note in
                    onRetryNotification(note)
                }
            )
        }
    }
}

struct V2NotificationPopover: View {
    let store: V2NotificationCenterStore
    let onSelect: (V2BoardNotification) -> Void
    let onRetry: (V2BoardNotification) -> Void

    @State private var selectedTab: V2NotificationFilterTab = .all

    var body: some View {
        let visible = store.filteredNotifications(for: selectedTab)
        let unread = store.unreadCount
        let urgentCount = store.urgentCount

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Text("Activity & Alerts")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)

                if unread > 0 {
                    V2StyledChip(
                        text: "\(unread) new",
                        tint: store.urgentUnreadCount > 0 ? V2Theme.dangerRed : V2Theme.focusBlue,
                        style: .outline
                    )
                }

                Spacer()

                if unread > 0 {
                    Button {
                        withAnimation(V2Theme.snappy) {
                            store.markAllRead()
                        }
                    } label: {
                        Text("Mark all read")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.focusBlue)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)

            // Filter tabs
            HStack(spacing: 5) {
                ForEach(V2NotificationFilterTab.allCases) { tab in
                    let active = selectedTab == tab
                    let countBadge: Int = (tab == .needsAttention) ? urgentCount : 0
                    Button {
                        withAnimation(V2Theme.snappy) {
                            selectedTab = tab
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(tab.label)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            if countBadge > 0 {
                                Text("\(countBadge)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.dangerRed)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        active ? Color.white.opacity(0.22) : V2Theme.dangerRed.opacity(0.15),
                                        in: Capsule()
                                    )
                            }
                        }
                        .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(active ? V2Theme.primaryFill : V2Theme.pillTrackBackground, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(active ? Color.clear : V2Theme.borderSubtle, lineWidth: 1)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            if visible.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: selectedTab == .needsAttention ? "checkmark.seal" : "bell.slash")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text(selectedTab == .needsAttention ? "No stuck or blocked agents" : "All caught up")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text(
                        selectedTab == .needsAttention
                            ? "Agents needing your input or recovery appear here."
                            : "Agent replies, review handoffs, and alerts will appear here."
                    )
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
                    .multilineTextAlignment(.center)
                }
                .padding(.vertical, 44)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { note in
                            V2NotificationPopoverRow(
                                notification: note,
                                isRetrying: store.isRetrying(pageID: note.pageID),
                                onSelect: { onSelect(note) },
                                onRetry: { onRetry(note) }
                            )
                            Rectangle()
                                .fill(V2Theme.borderSubtle)
                                .frame(height: 1)
                                .padding(.leading, 44)
                        }
                    }
                }
                .frame(maxHeight: 410)
            }
        }
        .frame(width: 410)
        .background(V2Theme.surface)
    }
}

private struct V2NotificationPopoverRow: View {
    let notification: V2BoardNotification
    let isRetrying: Bool
    let onSelect: () -> Void
    let onRetry: () -> Void

    @State private var hovered = false

    var body: some View {
        let accent = notification.kind.accentColor

        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: notification.kind.iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(V2Theme.surfaceRaised, in: Circle())

                if notification.isUnread {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(V2Theme.surface, lineWidth: 1.2))
                        .offset(x: 1, y: -1)
                }
            }
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(V2PlainText.humanize(notification.headline))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !notification.relativeTimeLabel.isEmpty {
                        Text(notification.relativeTimeLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }

                Text(V2PlainText.humanize(notification.taskTitle))
                    .font(.system(size: 12.5, weight: notification.isUnread ? .semibold : .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                if !notification.detail.isEmpty {
                    Text(V2PlainText.humanize(notification.detail))
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(2)
                }

                if notification.kind == .stuck {
                    HStack(spacing: 8) {
                        Button {
                            onRetry()
                        } label: {
                            HStack(spacing: 4) {
                                if isRetrying {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                Text(isRetrying ? "Retrying..." : "Retry on Brain host")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(V2Theme.primaryForeground)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 3.5)
                            .background(accent, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isRetrying)
                    }
                    .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            hovered ? V2Theme.surfaceRaised : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .onTapGesture {
            onSelect()
        }
    }
}

// MARK: - Live Transition Bottom Toast

struct V2LiveAlertToastPill: View {
    let notification: V2BoardNotification
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let accent = notification.kind.accentColor

        HStack(spacing: 10) {
            Image(systemName: notification.kind.iconName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(V2PlainText.humanize(notification.headline))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                Text(V2PlainText.humanize(notification.taskTitle))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: 340, alignment: .leading)

            Button {
                onOpen()
            } label: {
                Text("Open")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(V2Theme.primaryForeground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(V2Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1.2))
        .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
    }
}
#endif
