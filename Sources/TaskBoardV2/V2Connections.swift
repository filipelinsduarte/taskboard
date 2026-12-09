#if os(macOS)
import Foundation
import os
import Shared
import SwiftUI

enum V2ConnectionLevel: Equatable, Sendable {
    case ok
    case attention
    case broken

    var color: Color {
        switch self {
        case .ok: return V2Theme.doneGreen
        case .attention: return V2Theme.revisionOrange
        case .broken: return V2Theme.dangerRed
        }
    }
}

struct V2AgentRoutingStatus: Equatable, Sendable {
    let inboxExists: Bool
    let scriptExists: Bool
    let inboxDisplayPath: String
    let scriptDisplayPath: String
    var brainReachable: Bool = true
    var activeRunCount: Int = 0
    var latencyMs: Int? = nil
    var routeLabel: String? = nil

    var isReady: Bool {
        brainReachable || (inboxExists && scriptExists)
    }

    var level: V2ConnectionLevel {
        if brainReachable { return .ok }
        return (inboxExists && scriptExists) ? .attention : .broken
    }

    var missingPaths: [String] {
        var missing: [String] = []
        if !inboxExists { missing.append(inboxDisplayPath) }
        if !scriptExists { missing.append(scriptDisplayPath) }
        return missing
    }

    var sidebarDetail: String {
        let isRemote = BrainConfig.current.remoteEnabled
        if brainReachable {
            if isRemote {
                return activeRunCount > 0 ? "Remote · \(activeRunCount) running" : "Remote · Connected"
            }
            return activeRunCount > 0 ? "Local · \(activeRunCount) running" : "Local · Ready"
        }
        return (inboxExists && scriptExists) ? (isRemote ? "Remote offline" : "Brain offline") : "Needs setup"
    }

    var sheetDetail: String {
        let isRemote = BrainConfig.current.remoteEnabled
        if brainReachable {
            if isRemote {
                if let latencyMs, let routeLabel, !routeLabel.isEmpty {
                    return "Connected to your remote Brain host via \(routeLabel) (\(latencyMs) ms). Approvals, autonomous agents, and live progress stay synced automatically."
                }
                return "Connected to your remote Brain host. Approvals, autonomous agents, and live progress stay synced automatically."
            }
            return "Running local-first Brain (~/.taskboard). Approvals, MCP tools, and connected AI coding agents sync directly on this Mac."
        }
        return isRemote
            ? "Cannot reach your remote Brain host right now. Approvals stay queued safely in your outbox and retry automatically."
            : "Local Brain not initialized yet. Run scripts/setup.sh (or hand AGENT-SETUP.md to your coding agent) to connect."
    }
}

enum V2ConnectionsHelper {
    static let notionConnectionPrefixes = [
        "Connect Notion",
        "Reconnect Notion",
        "Repair Notion"
    ]

    static func hasNotionConnectionPrefix(_ status: String) -> Bool {
        notionConnectionPrefixes.contains { status.hasPrefix($0) }
    }

    static func parseNotionWatermark(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return Formatting.TimestampParser().parse(trimmed) ?? Formatting.dueDate(trimmed)
    }

    static func notionLevel(
        status: String,
        lastSync: Date?,
        pendingWrites: Int,
        now: Date = Date()
    ) -> V2ConnectionLevel {
        let needsConnection = hasNotionConnectionPrefix(status)
        let syncedWithinTwoHours = lastSync.map { now.timeIntervalSince($0) <= 2 * 3600 } ?? false

        if needsConnection {
            return syncedWithinTwoHours ? .attention : .broken
        }

        let lower = status.lowercased()
        let isStaleOffline = (lower.contains("offline") || lower.contains("temporarily unavailable"))
        let syncedVeryRecently = lastSync.map { now.timeIntervalSince($0) <= 600 } ?? false
        if pendingWrites > 0 || lower.contains("rate") || (isStaleOffline && !syncedVeryRecently) {
            return .attention
        }

        return .ok
    }

    static func notionSidebarDetail(
        status: String,
        lastSync: Date?,
        pendingWrites: Int,
        level: V2ConnectionLevel
    ) -> String {
        if pendingWrites > 0 {
            return "\(pendingWrites) saving"
        }

        switch level {
        case .broken:
            return status.hasPrefix("Connect Notion") ? "Not connected" : "Reconnect"
        case .attention:
            let lower = status.lowercased()
            if lower.contains("offline") || lower.contains("temporarily unavailable") { return "Reconnecting…" }
            if lower.contains("rate") { return "Busy - retrying" }
            if hasNotionConnectionPrefix(status) { return "Permission needed" }
            return "Needs attention"
        case .ok:
            if let lastSync {
                return "Synced \(localShortTime(lastSync))"
            }
            return "Connected"
        }
    }

    @MainActor
    static func readGmailConnectedAccount() -> String? {
        normalizedAccount(GmailSender.preferences.string(forKey: GmailSender.connectedKey))
    }

    @MainActor
    static func readOutlookConnectedAccount() -> String? {
        normalizedAccount(OutlookSender.preferences.string(forKey: OutlookSender.connectedKey))
    }

    static func normalizedAccount(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func checkSlackWebhookConfigured() -> Bool {
        let url = BrainConfig.current.brainHome
            .appendingPathComponent("secrets/slack_webhook")
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func checkAgentRouting() -> V2AgentRoutingStatus {
        let fm = FileManager.default
        let inboxURL = BrainConfig.current.brainHome
            .appendingPathComponent("inbox")
        var isDirectory: ObjCBool = false
        let inboxExists = fm.fileExists(atPath: inboxURL.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        let scriptExists = BrainConfig.resolveLocalBin("taskboard-brain") != nil || fm.fileExists(atPath: V2RevisionService.routeScriptURL.path)

        return V2AgentRoutingStatus(
            inboxExists: inboxExists,
            scriptExists: scriptExists,
            inboxDisplayPath: Formatting.abbreviatedPath(inboxURL.path),
            scriptDisplayPath: BrainConfig.resolveLocalBin("taskboard-brain") ?? Formatting.abbreviatedPath(V2RevisionService.routeScriptURL.path)
        )
    }

    private static let localDateTimeFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "d MMM, HH:mm"
        return OSAllocatedUnfairLock(initialState: formatter)
    }()

    private static let localShortTimeFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        return OSAllocatedUnfairLock(initialState: formatter)
    }()

    static func localDateTime(_ date: Date) -> String {
        localDateTimeFormatterLock.withLock { $0.string(from: date) }
    }

    static func localShortTime(_ date: Date) -> String {
        localShortTimeFormatterLock.withLock { $0.string(from: date) }
    }
}

enum V2SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case connections
    case usage
    case appearance
    case agentsSync

    var id: String { rawValue }

    var title: String {
        switch self {
        case .connections: return "Connections"
        case .usage: return "AI Usage"
        case .appearance: return "Appearance"
        case .agentsSync: return "Agents & Sync"
        }
    }

    var subtitle: String {
        switch self {
        case .connections: return "Notion, Gmail, Outlook, Slack, and Fireflies"
        case .usage: return "Claude, Codex, and Gemini subscription activity"
        case .appearance: return "Theme, card layout, and default views"
        case .agentsSync: return "Local Brain, MCP agents, optional remote host"
        }
    }

    var systemImage: String {
        switch self {
        case .connections: return "link"
        case .usage: return "gauge.with.dots.needle.67percent"
        case .appearance: return "paintbrush"
        case .agentsSync: return "cpu"
        }
    }
}

enum V2ConnectionsSection: String, Sendable {
    case notion
    case gmail
    case outlook
    case slack
    case fireflies
    case agentRouting
}

extension Notification.Name {
    static let v2ShowSettings = Notification.Name("taskBoardV2ShowSettings")
    static let v2ShowConnections = Notification.Name("taskBoardV2ShowConnections")
    static let v2ShowConnectionsSlack = Notification.Name("taskBoardV2ShowConnectionsSlack")
}
#endif
