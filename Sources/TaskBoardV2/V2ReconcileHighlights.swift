#if os(macOS)
import Foundation
import Observation
import Shared
import SwiftUI

struct V2ReconcileHighlight: Codable, Equatable, Sendable {
    let pageID: String
    let kind: String
    let badge: String
    let summary: String
    let evidenceDate: String
    let evidenceChannel: String
    let oldStatus: String
    let newStatus: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case pageID = "page_id"
        case kind
        case badge
        case summary
        case evidenceDate = "evidence_date"
        case evidenceChannel = "evidence_channel"
        case oldStatus = "old_status"
        case newStatus = "new_status"
        case updatedAt = "updated_at"
    }

    var isInboundReply: Bool {
        kind == "reopened"
    }

    var isReminderDue: Bool {
        kind == "reminder_due"
    }

    var isFollowUpEvolution: Bool {
        kind == "evolved_followup" || kind == "waiting"
    }

    var accentColor: Color {
        if isReminderDue {
            return V2Theme.revisionOrange
        }
        if isInboundReply {
            return V2Theme.focusBlue
        }
        return V2Theme.doneGreen
    }

    var iconName: String {
        if isReminderDue {
            return "bell.badge.fill"
        }
        if isInboundReply {
            return "envelope.badge.fill"
        }
        if isFollowUpEvolution {
            return "checkmark.seal.fill"
        }
        return "sparkles"
    }

    var bannerTitle: String {
        if !badge.isEmpty {
            return badge
        }
        if isReminderDue {
            return "Follow-up reminder due"
        }
        if isInboundReply {
            return "Reply detected"
        }
        if isFollowUpEvolution {
            return "Already acted on · Follow-up"
        }
        return "Auto-updated from live activity"
    }
}

@MainActor
@Observable
final class V2ReconcileHighlightsStore {
    static let shared = V2ReconcileHighlightsStore()

    private(set) var byPageID: [String: V2ReconcileHighlight] = [:]
    private var dismissedAtByPageID: [String: String] = [:]
    private var lastHighlightsModDate: Date?
    private var lastDismissedModDate: Date?
    private var hasLoadedOnce = false

    private struct FilePayload: Codable {
        let updatedAt: String?
        let items: [String: V2ReconcileHighlight]?

        enum CodingKeys: String, CodingKey {
            case updatedAt = "updated_at"
            case items
        }
    }

    static var highlightsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/reconcile-highlights.json")
    }

    static var dismissedURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/reconcile-highlights-dismissed.json")
    }

    private init() {
        reload()
    }

    func reload(force: Bool = false) {
        let fm = FileManager.default
        let hMod = (try? fm.attributesOfItem(atPath: Self.highlightsURL.path)[.modificationDate] as? Date)
        let dMod = (try? fm.attributesOfItem(atPath: Self.dismissedURL.path)[.modificationDate] as? Date)
        if !force && hasLoadedOnce && hMod == lastHighlightsModDate && dMod == lastDismissedModDate {
            return
        }
        hasLoadedOnce = true
        lastHighlightsModDate = hMod
        lastDismissedModDate = dMod

        if let dData = try? Data(contentsOf: Self.dismissedURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: dData) {
            dismissedAtByPageID = Dictionary(
                uniqueKeysWithValues: decoded.map { ($0.key.lowercased(), $0.value) }
            )
        } else {
            dismissedAtByPageID = [:]
        }

        guard let data = try? Data(contentsOf: Self.highlightsURL),
              let payload = try? JSONDecoder().decode(FilePayload.self, from: data),
              let items = payload.items else {
            if !byPageID.isEmpty {
                byPageID = [:]
            }
            return
        }

        var active: [String: V2ReconcileHighlight] = [:]
        for (key, value) in items {
            let norm = key.lowercased()
            if let dismissedISO = dismissedAtByPageID[norm], Self.isDismissed(dismissedISO: dismissedISO, updatedAtISO: value.updatedAt) {
                continue
            }
            active[norm] = value
        }
        if byPageID != active {
            byPageID = active
        }
    }

    private static let diskSaveQueue = DispatchQueue(label: "dev.taskboard.app.reconcile-dismiss", qos: .utility)

    nonisolated static func isDismissed(dismissedISO: String, updatedAtISO: String) -> Bool {
        if let dDate = V2LiveSessionsStore.parseISO(dismissedISO),
           let uDate = V2LiveSessionsStore.parseISO(updatedAtISO) {
            return dDate >= uDate
        }
        return dismissedISO >= updatedAtISO
    }

    func highlight(forPageID pageID: String?) -> V2ReconcileHighlight? {
        guard let pageID = pageID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !pageID.isEmpty else {
            return nil
        }
        return byPageID[pageID]
    }

    func dismiss(pageID: String?) {
        guard let pageID = pageID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !pageID.isEmpty else {
            return
        }
        dismissedAtByPageID[pageID] = Date().formatted(.iso8601)
        byPageID.removeValue(forKey: pageID)

        let snapshot = dismissedAtByPageID
        let targetURL = Self.dismissedURL
        Self.diskSaveQueue.async {
            let dir = targetURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: targetURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            }
        }
    }
}

struct V2ReconcileHighlightBanner: View {
    let highlight: V2ReconcileHighlight
    var compact: Bool = false
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        let accent = highlight.accentColor
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: highlight.iconName)
                .font(.system(size: compact ? 12.5 : 14, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 1.5)

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(alignment: .top, spacing: 6) {
                    Text(V2PlainText.humanize(highlight.bannerTitle))
                        .font(.system(size: compact ? 12.2 : 13.2, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !highlight.evidenceChannel.isEmpty {
                        V2StyledChip(text: highlight.evidenceChannel, tint: accent, style: .outline)
                            .fixedSize()
                    }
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
                        .help("Dismiss auto-detected highlight")
                    }
                }

                Text(V2PlainText.humanize(highlight.summary))
                    .font(compact ? V2Theme.micro : V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, compact ? 12 : 14)
        .padding(.vertical, compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 1)
        )
    }
}
#endif
