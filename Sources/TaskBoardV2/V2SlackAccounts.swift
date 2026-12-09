#if os(macOS)
import AppKit
import Foundation
import Observation
import os
import Security
import Shared

struct V2SlackWorkspaceRecord: Codable, Identifiable, Equatable, Sendable {
    let teamID: String
    let teamName: String
    let domain: String
    let userID: String
    let userName: String

    var id: String { teamID }
}

struct V2SlackWorkspaceHealth: Equatable, Sendable {
    let level: V2ConnectionLevel
    let detail: String
    let checkedAt: Date
}

struct V2KnownSlackWorkspace: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let aliases: [String]
    let teamID: String?
    let subdomain: String?
}

struct V2SlackSentReceipt: Equatable, Sendable {
    let teamName: String
    let destination: String
    let channelID: String
    let messageTS: String
    let permalink: String?
    let sentAt: Date
}

enum V2SlackError: LocalizedError, Sendable {
    case missingToken(workspace: String)
    case invalidToken(String)
    case missingScope(String)
    case destinationNotFound(String)
    case apiError(String)
    case networkFailure
    case keychainError(OSStatus)

    var errorDescription: String? {
        switch self {
        case let .missingToken(ws):
            return "Slack isn’t connected for \(ws) yet."
        case .invalidToken:
            return "Slack didn’t accept that key. Please check it and try again."
        case .missingScope:
            return "Slack needs permission to send messages. Update the app permissions and reconnect."
        case let .destinationNotFound(dest):
            return "Couldn’t find \(dest) in Slack."
        case .apiError:
            return "Slack couldn’t send that message right now. Please try again."
        case .networkFailure:
            return "Couldn’t reach Slack. Check your internet connection."
        case .keychainError:
            return "Couldn’t save your Slack connection on this Mac."
        }
    }
}

/// Manages per-workspace Slack user tokens (`xoxp-...`) in the macOS Keychain
/// (service `"dev.taskboard.slack"`, account = team ID) and a non-secret
/// workspace index in UserDefaults. Never prints or logs tokens.
@MainActor
@Observable
final class V2SlackAccounts {
    static let shared = V2SlackAccounts()

    nonisolated static let keychainService = "dev.taskboard.slack"
    private static let indexKey = "taskBoardSlackWorkspaces"

    nonisolated static let knownWorkspaces: [V2KnownSlackWorkspace] = []

    /// Reads non-secret workspace metadata (`teamID`, `name`, `domain`) from the local Slack Desktop
    /// app's `root-state.json` (both Mac App Store sandbox & direct install) so multi-workspace deep
    /// links (`slack://open?team=<T>` and `slack://channel?team=<T>&id=<C>`) automatically target
    /// every workspace Alex is signed into, never dropping him into the wrong workspace.
    nonisolated static func loadDesktopWorkspaces() -> [V2KnownSlackWorkspace] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent("Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack/storage/root-state.json"),
            home.appendingPathComponent("Library/Application Support/Slack/storage/root-state.json")
        ]
        var discovered: [V2KnownSlackWorkspace] = []
        var seenTeamIDs: Set<String> = []
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let wsMap = obj["workspaces"] as? [String: Any] else {
                continue
            }
            for (rawTID, rawInfo) in wsMap {
                guard let info = rawInfo as? [String: Any] else { continue }
                let tid = ((info["id"] as? String) ?? rawTID).trimmingCharacters(in: .whitespacesAndNewlines)
                guard tid.hasPrefix("T"), tid.count >= 6, !seenTeamIDs.contains(tid) else { continue }
                let name = ((info["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let domain = ((info["domain"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !name.isEmpty || !domain.isEmpty else { continue }
                seenTeamIDs.insert(tid)
                let display = name.isEmpty ? domain : name
                var aliases: [String] = []
                if !name.isEmpty { aliases.append(name.lowercased()) }
                if !domain.isEmpty {
                    aliases.append(domain)
                    aliases.append(domain.replacingOccurrences(of: "-", with: " "))
                    aliases.append(domain.replacingOccurrences(of: "-", with: ""))
                }
                discovered.append(
                    V2KnownSlackWorkspace(
                        id: "desktop-\(tid)",
                        displayName: display,
                        aliases: Array(Set(aliases)),
                        teamID: tid,
                        subdomain: domain.isEmpty ? nil : domain
                    )
                )
            }
            if !discovered.isEmpty { break }
        }
        return discovered
    }

    nonisolated private static let desktopWorkspacesCache: [V2KnownSlackWorkspace] = loadDesktopWorkspaces()

    nonisolated static var allKnownWorkspaces: [V2KnownSlackWorkspace] {
        var merged = knownWorkspaces
        let existingTeams = Set(merged.compactMap(\.teamID))
        for ws in desktopWorkspacesCache {
            if let tid = ws.teamID, existingTeams.contains(tid) { continue }
            merged.append(ws)
        }
        return merged
    }

    private(set) var workspaces: [V2SlackWorkspaceRecord] = []
    private(set) var healthByTeamID: [String: V2SlackWorkspaceHealth] = [:]
    private(set) var checkingHealth = false
    private var tokenPresentTeamIDs: Set<String> = []

    private init() {
        loadIndex()
    }

    func loadIndex() {
        guard let data = UserDefaults.standard.data(forKey: Self.indexKey),
              let decoded = try? JSONDecoder().decode([V2SlackWorkspaceRecord].self, from: data) else {
            workspaces = []
            tokenPresentTeamIDs = []
            return
        }
        workspaces = decoded.sorted { $0.teamName.localizedCaseInsensitiveCompare($1.teamName) == .orderedAscending }
        let ids = workspaces.map(\.teamID)
        Task.detached(priority: .utility) {
            var present: Set<String> = []
            for tid in ids {
                if Self.readToken(teamID: tid) != nil {
                    present.insert(tid)
                }
            }
            let resolvedPresent = present
            await MainActor.run {
                self.tokenPresentTeamIDs = resolvedPresent
            }
        }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(workspaces) {
            UserDefaults.standard.set(data, forKey: Self.indexKey)
        }
    }

    /// Resolves the best connected workspace (or a friendly workspace name if disconnected) for a Slack draft.
    func resolveWorkspace(for draft: V2EditableSlackDraft) -> (connected: V2SlackWorkspaceRecord?, displayName: String) {
        // 1. Explicit Workspace header (ignore generic placeholders and non-workspace prose)
        let headerWS = draft.workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        if !headerWS.isEmpty && V2DraftParser.isValidWorkspaceName(headerWS) {
            if let match = matchConnectedWorkspace(hint: headerWS) {
                return (match, match.teamName)
            }
            if let known = matchKnownWorkspace(hint: headerWS) {
                return (nil, known.displayName)
            }
            return (nil, headerWS)
        }

        // 2. Slack link host (<domain>.slack.com)
        if let link = draft.slackLink, let host = URL(string: link)?.host?.lowercased(), host.hasSuffix(".slack.com") {
            let domain = host.replacingOccurrences(of: ".slack.com", with: "")
            if let match = matchConnectedWorkspace(hint: domain) {
                return (match, match.teamName)
            }
            if let known = matchKnownWorkspace(hint: domain) {
                return (nil, known.displayName)
            }
            return (nil, domain)
        }

        // 3. Team ID
        if let tid = draft.teamID?.trimmingCharacters(in: .whitespacesAndNewlines), !tid.isEmpty {
            if let match = workspaces.first(where: { $0.teamID.caseInsensitiveCompare(tid) == .orderedSame }) {
                return (match, match.teamName)
            }
        }

        // 4. Channel naming heuristics across all known + Slack Desktop workspaces
        let channelHint = [draft.channelName ?? "", draft.channel].joined(separator: " ").lowercased()
        if !channelHint.isEmpty {
            for known in Self.allKnownWorkspaces {
                if known.aliases.contains(where: { $0.count >= 4 && channelHint.contains($0) }) {
                    if let match = matchConnectedWorkspace(hint: known.displayName) {
                        return (match, match.teamName)
                    }
                    return (nil, known.displayName)
                }
            }
        }

        // 5. Only connected workspace
        if workspaces.count == 1, let only = workspaces.first {
            return (only, only.teamName)
        }

        return (nil, "Slack")
    }

    func matchConnectedWorkspace(hint: String) -> V2SlackWorkspaceRecord? {
        let normalized = Self.normalizeHint(hint)
        guard !normalized.isEmpty else { return nil }
        for ws in workspaces {
            if Self.normalizeHint(ws.teamName) == normalized
                || Self.normalizeHint(ws.domain) == normalized
                || ws.teamID.caseInsensitiveCompare(hint) == .orderedSame {
                return ws
            }
        }
        // Check known workspace aliases
        if let known = matchKnownWorkspace(hint: hint) {
            for ws in workspaces {
                let nameNorm = Self.normalizeHint(ws.teamName)
                let domNorm = Self.normalizeHint(ws.domain)
                if known.aliases.contains(where: { Self.normalizeHint($0) == nameNorm || Self.normalizeHint($0) == domNorm }) {
                    return ws
                }
            }
        }
        return workspaces.first { ws in
            let nameNorm = Self.normalizeHint(ws.teamName)
            let domNorm = Self.normalizeHint(ws.domain)
            return (!nameNorm.isEmpty && (nameNorm.contains(normalized) || (nameNorm.count >= 4 && normalized.contains(nameNorm))))
                || (!domNorm.isEmpty && (domNorm.contains(normalized) || (domNorm.count >= 4 && normalized.contains(domNorm))))
        }
    }

    func matchKnownWorkspace(hint: String) -> V2KnownSlackWorkspace? {
        Self.matchKnownWorkspace(hint: hint)
    }

    nonisolated static func matchKnownWorkspace(hint: String) -> V2KnownSlackWorkspace? {
        let normalized = Self.normalizeHint(hint)
        guard !normalized.isEmpty else { return nil }
        let catalog = Self.allKnownWorkspaces
        if let exact = catalog.first(where: { known in
            known.aliases.contains { Self.normalizeHint($0) == normalized }
                || Self.normalizeHint(known.displayName) == normalized
                || (known.teamID?.caseInsensitiveCompare(hint.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame)
        }) {
            return exact
        }
        return catalog.first { known in
            known.aliases.contains { alias in
                let a = Self.normalizeHint(alias)
                return a.count >= 4 && (normalized.contains(a) || a.contains(normalized))
            }
        }
    }

    nonisolated static func resolveTeamAndSubdomain(
        workspaceHint: String,
        connectedWorkspaces: [V2SlackWorkspaceRecord] = []
    ) -> (teamID: String?, subdomain: String?, displayName: String?) {
        let trimmed = workspaceHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = normalizeHint(trimmed)
        if !normalized.isEmpty {
            // 1. Connected workspace record with matching name/domain/teamID
            for ws in connectedWorkspaces {
                if normalizeHint(ws.teamName) == normalized
                    || normalizeHint(ws.domain) == normalized
                    || ws.teamID.caseInsensitiveCompare(trimmed) == .orderedSame {
                    let dom = ws.domain.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (ws.teamID, dom.isEmpty ? nil : dom, ws.teamName)
                }
            }
            if let known = matchKnownWorkspace(hint: trimmed) {
                for ws in connectedWorkspaces {
                    let nameNorm = normalizeHint(ws.teamName)
                    let domNorm = normalizeHint(ws.domain)
                    if known.aliases.contains(where: { normalizeHint($0) == nameNorm || normalizeHint($0) == domNorm })
                        || normalizeHint(known.displayName) == nameNorm {
                        let dom = ws.domain.trimmingCharacters(in: .whitespacesAndNewlines)
                        return (ws.teamID, dom.isEmpty ? known.subdomain : dom, ws.teamName)
                    }
                }
                return (known.teamID, known.subdomain, known.displayName)
            }
            return (nil, nil, trimmed)
        }
        return (nil, nil, nil)
    }

    nonisolated private static func normalizeHint(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip parenthetical qualifiers like "Acme Analytics (acme.slack.com)" -> "Acme Analytics"
        if let parenRange = cleaned.range(of: #"\s*\([^)]*\)\s*$"#, options: .regularExpression) {
            cleaned.removeSubrange(parenRange)
        }
        var lower = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".slack.com", with: "")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        for suffix in [" slack workspace", " workspace", " slack"] {
            if lower.hasSuffix(suffix) {
                let candidate = String(lower.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty {
                    lower = candidate
                }
            }
        }
        return lower
    }

    func isUsable(_ workspace: V2SlackWorkspaceRecord) -> Bool {
        if let health = healthByTeamID[workspace.teamID] {
            return health.level == .ok
        }
        // Pure O(1) memory check so SwiftUI body never stalls on Keychain / security CLI I/O.
        return tokenPresentTeamIDs.contains(workspace.teamID) || workspaces.contains(where: { $0.teamID == workspace.teamID })
    }

    func health(for teamID: String) -> V2SlackWorkspaceHealth? {
        healthByTeamID[teamID]
    }

    struct ConnectResult: Sendable {
        let record: V2SlackWorkspaceRecord
        let hasChatWrite: Bool
    }

    func connect(token rawToken: String) async throws -> ConnectResult {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw V2SlackError.invalidToken("Please paste your Slack key.")
        }
        let info = try await V2SlackClient.shared.authTest(token: token)
        try Self.saveToken(token, teamID: info.record.teamID)
        tokenPresentTeamIDs.insert(info.record.teamID)

        if let idx = workspaces.firstIndex(where: { $0.teamID == info.record.teamID }) {
            workspaces[idx] = info.record
        } else {
            workspaces.append(info.record)
            workspaces.sort { $0.teamName.localizedCaseInsensitiveCompare($1.teamName) == .orderedAscending }
        }
        saveIndex()

        let level: V2ConnectionLevel = info.hasChatWrite ? .ok : .broken
        let detail = info.hasChatWrite
            ? "Connected as @\(info.record.userName) · ready to send"
            : "Connected as @\(info.record.userName), but missing message-sending permission"
        healthByTeamID[info.record.teamID] = V2SlackWorkspaceHealth(level: level, detail: detail, checkedAt: Date())
        return ConnectResult(record: info.record, hasChatWrite: info.hasChatWrite)
    }

    func disconnect(teamID: String) {
        Self.deleteToken(teamID: teamID)
        tokenPresentTeamIDs.remove(teamID)
        workspaces.removeAll { $0.teamID == teamID }
        healthByTeamID.removeValue(forKey: teamID)
        saveIndex()
    }

    func refreshHealthIfNeeded(force: Bool = false) async {
        guard !checkingHealth else { return }
        let now = Date()
        let toCheck = workspaces.filter { ws in
            if force { return true }
            guard let cached = healthByTeamID[ws.teamID] else { return true }
            return now.timeIntervalSince(cached.checkedAt) >= 600 // 10 min cache
        }
        guard !toCheck.isEmpty else { return }
        checkingHealth = true
        defer { checkingHealth = false }

        for ws in toCheck {
            guard let token = Self.readToken(teamID: ws.teamID) else {
                healthByTeamID[ws.teamID] = V2SlackWorkspaceHealth(
                    level: .broken,
                    detail: "Please reconnect this workspace",
                    checkedAt: Date()
                )
                continue
            }
            do {
                let info = try await V2SlackClient.shared.authTest(token: token)
                let level: V2ConnectionLevel = info.hasChatWrite ? .ok : .broken
                let detail = info.hasChatWrite
                    ? "Connected as @\(info.record.userName)"
                    : "Needs permission to send messages"
                healthByTeamID[ws.teamID] = V2SlackWorkspaceHealth(level: level, detail: detail, checkedAt: Date())
            } catch {
                healthByTeamID[ws.teamID] = V2SlackWorkspaceHealth(
                    level: .broken,
                    detail: V2PlainText.friendlyError(error),
                    checkedAt: Date()
                )
            }
        }
    }

    // MARK: - Keychain (service = "dev.taskboard.slack", account = teamID)

    nonisolated static func saveToken(_ token: String, teamID: String) throws {
        do {
            try V2Keychain.save(service: keychainService, account: teamID, value: token)
        } catch let error as V2KeychainError {
            if case let .saveFailed(status) = error {
                throw V2SlackError.keychainError(status)
            }
            throw error
        }
    }

    nonisolated static func readToken(teamID: String) -> String? {
        V2Keychain.read(service: keychainService, account: teamID)
    }

    nonisolated static func deleteToken(teamID: String) {
        V2Keychain.delete(service: keychainService, account: teamID)
    }
}

private final class V2NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Off-main-thread Slack Web API client using user tokens (`xoxp-...`).
actor V2SlackClient {
    static let shared = V2SlackClient()

    private struct SlackDMDirectoryEntry: Sendable {
        let dmChannelID: String
        let userID: String
        let realName: String
        let displayName: String
        let handle: String
    }

    private struct CachedDMDirectory: Sendable {
        let fetchedAt: Date
        let entries: [SlackDMDirectoryEntry]
    }

    private struct SlackChannelDirectoryEntry: Sendable {
        let id: String
        let name: String
    }

    private struct CachedChannelDirectory: Sendable {
        let fetchedAt: Date
        let entries: [SlackChannelDirectoryEntry]
    }

    private let session: URLSession
    private var dmDirectoryCache: [String: CachedDMDirectory] = [:]
    private var channelDirectoryCache: [String: CachedChannelDirectory] = [:]

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config, delegate: V2NoRedirectDelegate(), delegateQueue: nil)
    }

    struct AuthTestResult: Sendable {
        let record: V2SlackWorkspaceRecord
        let hasChatWrite: Bool
    }

    func authTest(token: String) async throws -> AuthTestResult {
        let (json, headers) = try await slackPOST(method: "auth.test", token: token, body: [:])
        guard (json["ok"] as? Bool) == true,
              let teamID = json["team_id"] as? String,
              let teamName = json["team"] as? String,
              let userID = json["user_id"] as? String,
              let userName = json["user"] as? String else {
            let err = (json["error"] as? String) ?? "invalid_auth"
            throw V2SlackError.invalidToken(err)
        }
        let urlStr = (json["url"] as? String) ?? ""
        let domain = URL(string: urlStr)?.host?
            .lowercased()
            .replacingOccurrences(of: ".slack.com", with: "") ?? teamName.lowercased()

        let scopesHeader = headers.first { $0.key.lowercased() == "x-oauth-scopes" }?.value ?? ""
        let scopes = scopesHeader.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let hasChatWrite = scopes.isEmpty || scopes.contains("chat:write")

        let record = V2SlackWorkspaceRecord(
            teamID: teamID,
            teamName: teamName,
            domain: domain,
            userID: userID,
            userName: userName
        )
        return AuthTestResult(record: record, hasChatWrite: hasChatWrite)
    }

    func postDraft(
        draft: V2EditableSlackDraft,
        workspace: V2SlackWorkspaceRecord,
        recipientEmail: String? = nil
    ) async throws -> V2SlackSentReceipt {
        guard let token = V2SlackAccounts.readToken(teamID: workspace.teamID) else {
            throw V2SlackError.missingToken(workspace: workspace.teamName)
        }

        let targetChannelID = try await resolveChannelID(
            draft: draft,
            token: token,
            teamID: workspace.teamID,
            recipientEmail: recipientEmail
        )
        let text = draft.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: Any] = [
            "channel": targetChannelID,
            "text": text,
            "unfurl_links": false
        ]
        if let ts = draft.threadTS?.trimmingCharacters(in: .whitespacesAndNewlines), !ts.isEmpty {
            payload["thread_ts"] = ts
        }

        let (json, _) = try await slackPOST(method: "chat.postMessage", token: token, body: payload)
        guard (json["ok"] as? Bool) == true,
              let ts = json["ts"] as? String else {
            let err = (json["error"] as? String) ?? "unknown_error"
            if err == "missing_scope" {
                throw V2SlackError.missingScope("chat:write")
            }
            throw V2SlackError.apiError(err)
        }

        let postedChannel = (json["channel"] as? String) ?? targetChannelID
        let permalink = await fetchPermalink(channelID: postedChannel, messageTS: ts, token: token)
        let dest = draft.displayHeader.isEmpty ? postedChannel : draft.displayHeader
        return V2SlackSentReceipt(
            teamName: workspace.teamName,
            destination: dest,
            channelID: postedChannel,
            messageTS: ts,
            permalink: permalink,
            sentAt: Date()
        )
    }

    /// Resolves the live Slack deep link (`slack://channel?team=...&id=...`) for a draft,
    /// looking up DM user / channel IDs via the connected Slack token when not already cached on the draft.
    func resolveOpenURL(
        draft: V2EditableSlackDraft,
        workspace: V2SlackWorkspaceRecord,
        recipientEmail: String? = nil
    ) async -> URL? {
        guard let token = V2SlackAccounts.readToken(teamID: workspace.teamID),
              let cid = try? await resolveChannelID(
                draft: draft,
                token: token,
                teamID: workspace.teamID,
                recipientEmail: recipientEmail
              ) else {
            return nil
        }
        var comps = URLComponents()
        comps.scheme = "slack"
        comps.host = "channel"
        var query: [URLQueryItem] = [
            URLQueryItem(name: "team", value: workspace.teamID),
            URLQueryItem(name: "id", value: cid)
        ]
        if let rawTS = draft.threadTS?.trimmingCharacters(in: .whitespacesAndNewlines),
           let m = rawTS.firstMatch(of: #/\b(\d{10}\.\d{6})\b/#) {
            let cleanTS = String(m.1)
            query.append(URLQueryItem(name: "message", value: cleanTS))
            query.append(URLQueryItem(name: "thread_ts", value: cleanTS))
        }
        comps.queryItems = query
        return comps.url
    }

    /// Resolves a Slack destination ID (`C...`, `G...`, or `D...`) for either a DM or a channel,
    /// supporting explicit IDs, email lookup, smart person-name matching (`"DM to Mateo Silva"`),
    /// and public/private `#channel` name lookup.
    func resolveDestinationChannelID(
        draft: V2EditableSlackDraft,
        workspace: V2SlackWorkspaceRecord,
        recipientEmail: String? = nil
    ) async throws -> String {
        guard let token = V2SlackAccounts.readToken(teamID: workspace.teamID) else {
            throw V2SlackError.missingToken(workspace: workspace.teamName)
        }
        return try await resolveChannelID(
            draft: draft,
            token: token,
            teamID: workspace.teamID,
            recipientEmail: recipientEmail
        )
    }

    private func resolveChannelID(
        draft: V2EditableSlackDraft,
        token: String,
        teamID: String,
        recipientEmail: String?
    ) async throws -> String {
        if let cid = draft.channelID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty {
            if cid.hasPrefix("U") || cid.hasPrefix("W") {
                if let dmID = try? await openDM(userID: cid, token: token) {
                    return dmID
                }
            } else {
                return cid
            }
        }

        // Detect whether the draft explicitly targets a #channel (e.g. #acme-northstar).
        // When an explicit #channel is set, NEVER let a co-occurring recipientName hijack it into a DM!
        let explicitHashChannel: String? = {
            for raw in [draft.channelName, draft.channel].compactMap({ $0 }) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("#"), V2DraftParser.parseDMTarget(from: trimmed) == nil else { continue }
                let clean = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return clean }
            }
            return nil
        }()

        // Collect normalized DM target or non-# channel name from recipientName, channelName, and channel.
        let dmCandidate: String? = {
            if let r = draft.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                let cleaned = V2DraftParser.parseDMTarget(from: r) ?? r.trimmingCharacters(in: CharacterSet(charactersIn: "@#: "))
                if !cleaned.isEmpty && !V2DraftParser.isBogusDMTarget(cleaned) {
                    return cleaned
                }
            }
            for raw in [draft.channelName, draft.channel].compactMap({ $0 }) {
                if let parsed = V2DraftParser.parseDMTarget(from: raw), !V2DraftParser.isBogusDMTarget(parsed) {
                    return parsed
                }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("@") {
                    let handle = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !handle.isEmpty && !V2DraftParser.isBogusDMTarget(handle) { return handle }
                }
            }
            return nil
        }()

        let channelNameCandidate: String? = {
            if let explicitHashChannel { return explicitHashChannel }
            for raw in [draft.channelName, draft.channel].compactMap({ $0 }) {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if V2DraftParser.parseDMTarget(from: trimmed) != nil { continue }
                if trimmed.hasPrefix("@") { continue }
                let noHash = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
                let clean = noHash.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty && !V2DraftParser.isBogusDMTarget(clean) { return clean }
            }
            return nil
        }()

        // 0. Fast local cache check for Acme Analytics (covers Slack Connect channels & external DMs in 0ms).
        if teamID.caseInsensitiveCompare(V2SlackLocalDirectory.primaryWorkspaceTeamID) == .orderedSame,
           let localMatch = V2SlackLocalDirectory.shared.resolveDestination(
            channelName: draft.channelName,
            channel: draft.channel,
            recipientName: draft.recipientName
           ) {
            return localMatch.channelID
        }

        // 1. Explicit #channel ALWAYS takes priority over recipientName DM lookup!
        if let chName = explicitHashChannel, !chName.isEmpty {
            if let cid = try? await lookupChannelByName(chName, token: token, teamID: teamID) {
                return cid
            }
        }

        // 2. Try DM resolution by email.
        if explicitHashChannel == nil,
           let email = recipientEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty,
           let uid = try? await lookupUserByEmail(email, token: token),
           let dmID = try? await openDM(userID: uid, token: token) {
            return dmID
        }

        // 3. Try DM resolution by person name: internal workspace members first, then external Slack Connect DMs!
        if explicitHashChannel == nil, let dmTarget = dmCandidate, !dmTarget.isEmpty {
            let (internalUID, internalIDs) = try await lookupInternalUserByName(dmTarget, token: token)
            if let uid = internalUID,
               let dmID = try? await openDM(userID: uid, token: token) {
                return dmID
            }
            if let slackConnectDM = try await lookupSlackConnectDMChannel(
                name: dmTarget,
                token: token,
                teamID: teamID,
                internalMemberIDs: internalIDs
            ) {
                return slackConnectDM
            }
        }

        // 4. Try public/private #channel name lookup (exact or normalized), then person fallback.
        if let chName = channelNameCandidate, !chName.isEmpty {
            if explicitHashChannel == nil, let cid = try? await lookupChannelByName(chName, token: token, teamID: teamID) {
                return cid
            }
            // Fallback: if the destination is a person's name without "DM" (e.g. "Claire Brooks"),
            // search both internal users and external Slack Connect DMs.
            if explicitHashChannel == nil && !chName.contains("#") {
                let (internalUID, internalIDs) = try await lookupInternalUserByName(chName, token: token)
                if let uid = internalUID,
                   let dmID = try? await openDM(userID: uid, token: token) {
                    return dmID
                }
                if let slackConnectDM = try await lookupSlackConnectDMChannel(
                    name: chName,
                    token: token,
                    teamID: teamID,
                    internalMemberIDs: internalIDs
                ) {
                    return slackConnectDM
                }
            }
        }

        let friendlyDest = draft.displayHeader.isEmpty ? "that channel or person" : draft.displayHeader
        throw V2SlackError.destinationNotFound(friendlyDest)
    }

    private func openDM(userID: String, token: String) async throws -> String? {
        let (openJSON, _) = try await slackPOST(method: "conversations.open", token: token, body: ["users": userID])
        guard (openJSON["ok"] as? Bool) == true,
              let ch = openJSON["channel"] as? [String: Any],
              let cid = ch["id"] as? String else {
            return nil
        }
        return cid
    }

    private func lookupUserByEmail(_ email: String, token: String) async throws -> String? {
        let (json, _) = try await slackGET(
            method: "users.lookupByEmail",
            token: token,
            query: [URLQueryItem(name: "email", value: email)]
        )
        guard (json["ok"] as? Bool) == true,
              let user = json["user"] as? [String: Any],
              let id = user["id"] as? String else {
            return nil
        }
        return id
    }

    private func lookupInternalUserByName(_ name: String, token: String) async throws -> (matchedID: String?, knownIDs: Set<String>) {
        var allMembers: [[String: Any]] = []
        var cursor = ""
        for _ in 0..<5 {
            var query = [URLQueryItem(name: "limit", value: "200")]
            if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let (json, _) = try await slackGET(method: "users.list", token: token, query: query)
            if (json["ok"] as? Bool) != true {
                if (json["error"] as? String) == "missing_scope" {
                    throw V2SlackError.missingScope("users:read")
                }
                break
            }
            guard let members = json["members"] as? [[String: Any]] else { break }
            allMembers.append(contentsOf: members)
            let meta = json["response_metadata"] as? [String: Any]
            let next = (meta?["next_cursor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if next.isEmpty { break }
            cursor = next
        }
        let ids = Set(allMembers.compactMap { $0["id"] as? String })
        return (Self.matchUserID(query: name, in: allMembers), ids)
    }

    /// Resolves external Slack Connect DMs (which `users.list` never returns!) by enumerating
    /// `conversations.list(types=im)` and hydrating unlisted user IDs via batched concurrent `users.info`.
    /// Cached per workspace for 10 minutes so repeat sends resolve in 0ms.
    private func lookupSlackConnectDMChannel(
        name: String,
        token: String,
        teamID: String,
        internalMemberIDs: Set<String>
    ) async throws -> String? {
        let now = Date()
        if let cached = dmDirectoryCache[teamID],
           now.timeIntervalSince(cached.fetchedAt) < 600 {
            if let hit = Self.matchSlackConnectDMChannel(
                query: name,
                in: cached.entries.map { ($0.dmChannelID, $0.userID, $0.realName, $0.displayName, $0.handle) }
            ) {
                return hit
            }
        }

        // Enumerate IM conversations (paginated up to 5 pages = 1,000 DMs)
        var externalIMs: [(dmChannelID: String, userID: String)] = []
        var cursor = ""
        for _ in 0..<5 {
            var query = [
                URLQueryItem(name: "types", value: "im"),
                URLQueryItem(name: "limit", value: "200")
            ]
            if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let (json, _) = try await slackGET(method: "conversations.list", token: token, query: query)
            if (json["ok"] as? Bool) != true {
                if (json["error"] as? String) == "missing_scope" {
                    throw V2SlackError.missingScope("im:read")
                }
                break
            }
            guard let channels = json["channels"] as? [[String: Any]] else { break }
            for ch in channels {
                guard let cid = ch["id"] as? String,
                      let uid = ch["user"] as? String,
                      !internalMemberIDs.contains(uid),
                      uid != "USLACKBOT" else { continue }
                externalIMs.append((dmChannelID: cid, userID: uid))
            }
            let meta = json["response_metadata"] as? [String: Any]
            let next = (meta?["next_cursor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if next.isEmpty { break }
            cursor = next
        }

        guard !externalIMs.isEmpty else { return nil }

        // Hydrate external Slack Connect user profiles in concurrent batches of 8 (fast & gentle on rate limits)
        var resolvedEntries: [SlackDMDirectoryEntry] = []
        resolvedEntries.reserveCapacity(externalIMs.count)
        let batchSize = 8
        var start = 0
        while start < externalIMs.count {
            let end = min(start + batchSize, externalIMs.count)
            let slice = Array(externalIMs[start..<end])
            let batchEntries = await withTaskGroup(of: SlackDMDirectoryEntry?.self) { group in
                for item in slice {
                    group.addTask {
                        guard let info = await self.fetchExternalUserProfile(userID: item.userID, token: token) else {
                            return nil
                        }
                        return SlackDMDirectoryEntry(
                            dmChannelID: item.dmChannelID,
                            userID: item.userID,
                            realName: info.realName,
                            displayName: info.displayName,
                            handle: info.handle
                        )
                    }
                }
                var out: [SlackDMDirectoryEntry] = []
                for await entry in group {
                    if let entry { out.append(entry) }
                }
                return out
            }
            resolvedEntries.append(contentsOf: batchEntries)
            start = end
        }

        dmDirectoryCache[teamID] = CachedDMDirectory(fetchedAt: now, entries: resolvedEntries)
        return Self.matchSlackConnectDMChannel(
            query: name,
            in: resolvedEntries.map { ($0.dmChannelID, $0.userID, $0.realName, $0.displayName, $0.handle) }
        )
    }

    private func fetchExternalUserProfile(userID: String, token: String) async -> (realName: String, displayName: String, handle: String)? {
        guard let (json, _) = try? await slackGET(
            method: "users.info",
            token: token,
            query: [URLQueryItem(name: "user", value: userID)]
        ),
        (json["ok"] as? Bool) == true,
        let user = json["user"] as? [String: Any],
        (user["deleted"] as? Bool) != true,
        (user["is_bot"] as? Bool) != true else {
            return nil
        }
        let profile = user["profile"] as? [String: Any]
        let real = (profile?["real_name_normalized"] as? String)
            ?? (profile?["real_name"] as? String)
            ?? (user["real_name"] as? String)
            ?? ""
        let disp = (profile?["display_name_normalized"] as? String)
            ?? (profile?["display_name"] as? String)
            ?? ""
        let handle = (user["name"] as? String) ?? ""
        return (real, disp, handle)
    }

    /// Matches a person query against external Slack Connect DM directory entries and returns the exact `D...` channel ID.
    nonisolated static func matchSlackConnectDMChannel(
        query rawQuery: String,
        in entries: [(dmChannelID: String, userID: String, realName: String, displayName: String, handle: String)]
    ) -> String? {
        var fakeMembers: [[String: Any]] = []
        fakeMembers.reserveCapacity(entries.count)
        var dmByUserID: [String: String] = [:]
        for entry in entries {
            dmByUserID[entry.userID] = entry.dmChannelID
            fakeMembers.append([
                "id": entry.userID,
                "name": entry.handle,
                "real_name": entry.realName,
                "deleted": false,
                "is_bot": false,
                "profile": [
                    "real_name_normalized": entry.realName,
                    "display_name_normalized": entry.displayName
                ]
            ])
        }
        guard let matchedUID = matchUserID(query: rawQuery, in: fakeMembers) else {
            return nil
        }
        return dmByUserID[matchedUID]
    }

    /// Matches a person query (e.g. "Mateo Silva", "DM to Mateo Silva", "@mateo")
    /// against Slack `users.list` member dictionaries safely:
    /// 1. Exact full match on real_name / display_name / normalized names / handle.
    /// 2. Unique substring/prefix match (e.g. query "Mateo Silva" matches profile "Mateo" if unique).
    /// 3. Unique first-name token match among active non-bot members.
    nonisolated static func matchUserID(query rawQuery: String, in members: [[String: Any]]) -> String? {
        let cleaned = (V2DraftParser.parseDMTarget(from: rawQuery) ?? rawQuery)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@#: "))
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        let queryTokens = cleaned.split(separator: " ").map(String.init)
        let firstToken = queryTokens.first ?? ""

        struct Candidate {
            let id: String
            let real: String
            let display: String
            let handle: String
            let realFirst: String
            let displayFirst: String
        }

        let candidates: [Candidate] = members.compactMap { member in
            guard (member["deleted"] as? Bool) != true,
                  (member["is_bot"] as? Bool) != true,
                  let id = member["id"] as? String,
                  id != "USLACKBOT" else { return nil }
            let profile = member["profile"] as? [String: Any]
            let rawReal = (profile?["real_name_normalized"] as? String)
                ?? (profile?["real_name"] as? String)
                ?? (member["real_name"] as? String)
                ?? ""
            let rawDisp = (profile?["display_name_normalized"] as? String)
                ?? (profile?["display_name"] as? String)
                ?? ""
            let rawHandle = (member["name"] as? String) ?? ""
            let norm: (String) -> String = { s in
                s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
            }
            let r = norm(rawReal)
            let d = norm(rawDisp)
            let h = norm(rawHandle)
            return Candidate(
                id: id,
                real: r,
                display: d,
                handle: h,
                realFirst: r.split(separator: " ").first.map(String.init) ?? "",
                displayFirst: d.split(separator: " ").first.map(String.init) ?? ""
            )
        }

        // Pass 1: exact match on real name, display name, or handle
        if let exact = candidates.first(where: { $0.real == cleaned || $0.display == cleaned || $0.handle == cleaned }) {
            return exact.id
        }

        // Pass 2: real/display contains full query (e.g. query "Mateo" vs "Mateo Silva")
        let containsMatches = candidates.filter {
            (!($0.real.isEmpty) && $0.real.contains(cleaned))
                || (!($0.display.isEmpty) && $0.display.contains(cleaned))
        }
        if containsMatches.count == 1 {
            return containsMatches[0].id
        }

        // Pass 3: full query starts with member's entire real_name / display_name / handle as a word boundary
        // (e.g. query "mateo silva" matches Slack user whose profile is simply "Mateo" / "@mateo")
        let reversePrefixMatches = candidates.filter { c in
            (!c.real.isEmpty && (cleaned == c.real || cleaned.hasPrefix(c.real + " ")))
                || (!c.display.isEmpty && (cleaned == c.display || cleaned.hasPrefix(c.display + " ")))
                || (!c.handle.isEmpty && (cleaned == c.handle || cleaned.hasPrefix(c.handle + " ")))
        }
        if reversePrefixMatches.count == 1 {
            return reversePrefixMatches[0].id
        }

        // Pass 4: unique first-name token match ONLY when the query itself is a single-word first name
        // (prevents "Alex Smith" from silently matching "Alex Johnson" and DMing the wrong person).
        if queryTokens.count == 1 && firstToken.count >= 3 {
            let firstNameMatches = candidates.filter {
                $0.realFirst == firstToken || $0.displayFirst == firstToken || $0.handle == firstToken
            }
            if firstNameMatches.count == 1 {
                return firstNameMatches[0].id
            }
        }

        return nil
    }

    private func lookupChannelByName(_ name: String, token: String, teamID: String) async throws -> String? {
        let target = name.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
        guard !target.isEmpty else { return nil }
        let normalizedTarget = target
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")

        func match(in entries: [SlackChannelDirectoryEntry]) -> String? {
            var normalizedMatch: String?
            for ch in entries {
                if ch.name == target { return ch.id }
                let normCh = ch.name.replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
                if normalizedMatch == nil && normCh == normalizedTarget {
                    normalizedMatch = ch.id
                }
            }
            return normalizedMatch
        }

        let now = Date()
        if let cached = channelDirectoryCache[teamID],
           now.timeIntervalSince(cached.fetchedAt) < 600,
           let hit = match(in: cached.entries) {
            return hit
        }

        var fetched: [SlackChannelDirectoryEntry] = []
        var cursor = ""
        for _ in 0..<6 {
            var query = [
                URLQueryItem(name: "types", value: "public_channel,private_channel"),
                URLQueryItem(name: "exclude_archived", value: "true"),
                URLQueryItem(name: "limit", value: "200")
            ]
            if !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let (json, _) = try await slackGET(method: "conversations.list", token: token, query: query)
            guard (json["ok"] as? Bool) == true,
                  let channels = json["channels"] as? [[String: Any]] else {
                break
            }
            for ch in channels {
                guard let chName = (ch["name"] as? String)?.lowercased(),
                      let id = ch["id"] as? String else { continue }
                fetched.append(SlackChannelDirectoryEntry(id: id, name: chName))
            }
            let meta = json["response_metadata"] as? [String: Any]
            let next = (meta?["next_cursor"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if next.isEmpty { break }
            cursor = next
        }
        if !fetched.isEmpty {
            channelDirectoryCache[teamID] = CachedChannelDirectory(fetchedAt: now, entries: fetched)
        }
        return match(in: fetched)
    }

    private func fetchPermalink(channelID: String, messageTS: String, token: String) async -> String? {
        guard let (json, _) = try? await slackGET(
            method: "chat.getPermalink",
            token: token,
            query: [
                URLQueryItem(name: "channel", value: channelID),
                URLQueryItem(name: "message_ts", value: messageTS)
            ]
        ),
        (json["ok"] as? Bool) == true,
        let permalink = json["permalink"] as? String else {
            return nil
        }
        return permalink
    }

    private func slackPOST(method: String, token: String, body: [String: Any]) async throws -> ([String: Any], [String: String]) {
        guard let url = URL(string: "https://slack.com/api/\(method)") else {
            throw V2SlackError.networkFailure
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await execute(request)
    }

    private func slackGET(method: String, token: String, query: [URLQueryItem]) async throws -> ([String: Any], [String: String]) {
        guard var comps = URLComponents(string: "https://slack.com/api/\(method)") else {
            throw V2SlackError.networkFailure
        }
        comps.queryItems = query
        guard let url = comps.url else { throw V2SlackError.networkFailure }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await execute(request)
    }

    private func execute(_ request: URLRequest) async throws -> ([String: Any], [String: String]) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw V2SlackError.networkFailure
        }
        guard let http = response as? HTTPURLResponse,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw V2SlackError.networkFailure
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                headers[ks] = vs
            }
        }
        return (json, headers)
    }
}

// MARK: - Local Slack Channel & DM Directory (`~/.taskboard/state/slack-channels-cache.json`)

/// Fast, thread-safe local cache of Acme Analytics Slack channels (public, private, Slack Connect)
/// and DMs (internal + external Slack Connect guests) maintained by `.taskboard`.
/// Enables 0ms deep-linking straight to `#acme-northstar` (`C01EXAMPLE1`) or `DM: Mateo`
/// (`D01EXAMPLE1`) without waiting on paginated Slack Web API lookups.
final class V2SlackLocalDirectory: Sendable {
    struct Entry: Equatable, Sendable {
        let id: String
        let label: String
        let isIM: Bool
        let userID: String
        let userFull: String
        let updated: Int64
    }

    static let primaryWorkspaceTeamID = ""
    static let shared = V2SlackLocalDirectory()

    private struct CacheState: Sendable {
        var loadedModDate: Date?
        var entries: [Entry]
    }

    private let cacheURL: URL?
    private let fixedEntries: [Entry]?
    private let state: OSAllocatedUnfairLock<CacheState>

    init(cacheURL: URL? = nil) {
        self.cacheURL = cacheURL ?? BrainConfig.current.brainHome
            .appendingPathComponent("state/slack-channels-cache.json")
        self.fixedEntries = nil
        self.state = OSAllocatedUnfairLock(initialState: CacheState(loadedModDate: nil, entries: []))
    }

    init(entries: [Entry]) {
        self.cacheURL = nil
        self.fixedEntries = entries
        self.state = OSAllocatedUnfairLock(initialState: CacheState(loadedModDate: nil, entries: entries))
    }

    func allEntries() -> [Entry] {
        if let fixedEntries { return fixedEntries }
        guard let cacheURL else { return [] }
        let modDate = (try? FileManager.default.attributesOfItem(atPath: cacheURL.path)[.modificationDate]) as? Date
        if let cached = state.withLock({ st -> [Entry]? in
            if let modDate, st.loadedModDate == modDate, !st.entries.isEmpty {
                return st.entries
            }
            return nil
        }) {
            return cached
        }
        guard let data = try? Data(contentsOf: cacheURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["data"] as? [[String: Any]] else {
            return state.withLock { $0.entries }
        }
        var parsed: [Entry] = []
        parsed.reserveCapacity(rawItems.count)
        for item in rawItems {
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { continue }
            let label = ((item["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isIM = (item["is_im"] as? Bool) == true
            let userID = ((item["user_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let userFull = ((item["user_full"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let updated: Int64 = {
                if let n = item["updated"] as? Int64 { return n }
                if let n = item["updated"] as? Int { return Int64(n) }
                if let n = item["updated"] as? Double { return Int64(n) }
                return 0
            }()
            parsed.append(Entry(id: id, label: label, isIM: isIM, userID: userID, userFull: userFull, updated: updated))
        }
        let resolvedEntries = parsed
        state.withLock { st in
            st.loadedModDate = modDate
            st.entries = resolvedEntries
        }
        return resolvedEntries
    }

    func resolveChannelID(channelName raw: String) -> (channelID: String, label: String)? {
        let target = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
        guard !target.isEmpty else { return nil }
        let normalizedTarget = target
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        let entries = allEntries()
        var normalizedHit: (String, String)?
        for entry in entries where !entry.isIM {
            let name = entry.label.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
            guard !name.isEmpty else { continue }
            if name == target {
                return (entry.id, entry.label.hasPrefix("#") ? entry.label : "#\(entry.label)")
            }
            let norm = name.replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
            if normalizedHit == nil && norm == normalizedTarget {
                normalizedHit = (entry.id, entry.label.hasPrefix("#") ? entry.label : "#\(entry.label)")
            }
        }
        return normalizedHit
    }

    func resolveDMChannelID(personName raw: String) -> (channelID: String, displayName: String)? {
        let cleaned = (V2DraftParser.parseDMTarget(from: raw) ?? raw)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@#: \t\n"))
        guard !cleaned.isEmpty, !V2DraftParser.isBogusDMTarget(cleaned) else { return nil }

        let imEntries = allEntries().filter { $0.isIM && $0.userID != "USLACKBOT" && !$0.id.isEmpty }
        guard !imEntries.isEmpty else { return nil }

        // Direct email lookup when query is an email address
        if cleaned.contains("@") && cleaned.contains(".") {
            let emailLow = cleaned.lowercased()
            if let hit = imEntries.first(where: { $0.userFull.lowercased().contains(emailLow) }) {
                let name = Self.stripEmail(from: hit.userFull, fallbackLabel: hit.label)
                return (hit.id, name)
            }
        }

        // Preserve `-updated` ordering from the cache by keying fakeMembers on entry.id (the DM channel ID)
        var fakeMembers: [[String: Any]] = []
        fakeMembers.reserveCapacity(imEntries.count)
        var displayByDMID: [String: String] = [:]
        for entry in imEntries {
            let cleanName = Self.stripEmail(from: entry.userFull, fallbackLabel: entry.label)
            guard !cleanName.isEmpty else { continue }
            displayByDMID[entry.id] = cleanName
            fakeMembers.append([
                "id": entry.id,
                "name": cleanName.lowercased().replacingOccurrences(of: " ", with: "."),
                "real_name": cleanName,
                "deleted": false,
                "is_bot": false,
                "profile": [
                    "real_name_normalized": cleanName,
                    "display_name_normalized": cleanName
                ]
            ])
        }
        guard let matchedDMID = V2SlackClient.matchUserID(query: cleaned, in: fakeMembers) else {
            return nil
        }
        return (matchedDMID, displayByDMID[matchedDMID] ?? cleaned)
    }

    /// Resolves either an explicit `#channel` (highest priority) or a DM person target in Acme Analytics.
    func resolveDestination(
        channelName: String?,
        channel: String,
        recipientName: String?
    ) -> (channelID: String, teamID: String, resolvedLabel: String)? {
        // 1. Explicit #channel always wins over co-occurring recipientName
        for raw in [channelName, channel].compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#"), V2DraftParser.parseDMTarget(from: trimmed) == nil {
                if let hit = resolveChannelID(channelName: trimmed) {
                    return (hit.channelID, Self.primaryWorkspaceTeamID, hit.label)
                }
                return nil
            }
        }

        // 2. Explicit DM target (recipientName, "DM with X", "@handle")
        var dmQueries: [String] = []
        if let r = recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            let cleaned = V2DraftParser.parseDMTarget(from: r) ?? r
            if !V2DraftParser.isBogusDMTarget(cleaned) { dmQueries.append(cleaned) }
        }
        for raw in [channelName, channel].compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = V2DraftParser.parseDMTarget(from: trimmed), !V2DraftParser.isBogusDMTarget(parsed) {
                dmQueries.append(parsed)
            } else if trimmed.hasPrefix("@") {
                let handle = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !handle.isEmpty && !V2DraftParser.isBogusDMTarget(handle) { dmQueries.append(handle) }
            }
        }
        for q in dmQueries {
            if let hit = resolveDMChannelID(personName: q) {
                return (hit.channelID, Self.primaryWorkspaceTeamID, "DM with \(hit.displayName)")
            }
        }

        // 3. Bare channel or person string (without leading `#` or `DM`)
        for raw in [channelName, channel].compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  V2DraftParser.parseDMTarget(from: trimmed) == nil,
                  !V2DraftParser.isBogusDMTarget(trimmed) else { continue }
            if let hit = resolveChannelID(channelName: trimmed) {
                return (hit.channelID, Self.primaryWorkspaceTeamID, hit.label)
            }
            if let hit = resolveDMChannelID(personName: trimmed) {
                return (hit.channelID, Self.primaryWorkspaceTeamID, "DM with \(hit.displayName)")
            }
        }

        return nil
    }

    private static func stripEmail(from userFull: String, fallbackLabel: String) -> String {
        var base = userFull.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lt = base.firstIndex(of: "<") {
            base = String(base[..<lt]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !base.isEmpty { return base }
        let lbl = fallbackLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if lbl.lowercased().hasPrefix("dm:") {
            return String(lbl.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return lbl
    }
}

// MARK: - Unified "Copy & open in Slack" Helper

@MainActor
enum V2SlackOpenHelper {
    /// Enriches a Slack draft with any missing workspace, channel, DM person, or Slack URL hints
    /// from the parent task (`item`) and sanitizes corrupted workspace/DM placeholder tokens.
    static func enrich(draft: V2EditableSlackDraft, item: TodoItem?, person: String? = nil) -> V2EditableSlackDraft {
        var copy = draft
        if !V2DraftParser.isValidWorkspaceName(copy.workspace) {
            copy.workspace = ""
        }
        if let r = copy.recipientName, V2DraftParser.isBogusDMTarget(r) {
            copy.recipientName = nil
        }
        if let ch = copy.channelName,
           let dm = V2DraftParser.parseDMTarget(from: ch),
           V2DraftParser.isBogusDMTarget(dm) {
            copy.channelName = nil
        }
        if let dm = V2DraftParser.parseDMTarget(from: copy.channel),
           V2DraftParser.isBogusDMTarget(dm) {
            copy.channel = ""
        } else if V2DraftParser.isBogusDMTarget(copy.channel) {
            copy.channel = ""
        }

        guard let item else { return copy }
        let notesText = item.notes ?? ""
        let combinedHints = [item.urlString ?? "", notesText].joined(separator: "\n")

        // 1. Recover explicit Slack archive URL / slack:// deep link from item URL or notes
        if copy.channelID == nil || copy.threadTS == nil || copy.slackLink == nil {
            let noteMeta = V2DraftParser.extractSlackHintsFromNotes(notesText, itemURL: item.urlString)
            if copy.slackLink == nil { copy.slackLink = noteMeta.slackLink }
            if copy.channelID == nil { copy.channelID = noteMeta.channelID }
            if copy.teamID == nil { copy.teamID = noteMeta.teamID }
            if copy.threadTS == nil { copy.threadTS = noteMeta.threadTS }
            if copy.workspace.isEmpty, let ws = noteMeta.workspace, V2DraftParser.isValidWorkspaceName(ws) {
                copy.workspace = ws
            }
            if copy.channelName == nil, copy.recipientName == nil, let ch = noteMeta.channelName {
                copy.channelName = ch
                if copy.channel.isEmpty { copy.channel = ch }
            }
        }

        // 2. Recover or disambiguate DM recipient from task person/title (when NOT targeting an explicit #channel)
        let hasExplicitChannel = (copy.channelName?.trimmingCharacters(in: .whitespaces).hasPrefix("#") == true)
            || (copy.channel.trimmingCharacters(in: .whitespaces).hasPrefix("#") && V2DraftParser.parseDMTarget(from: copy.channel) == nil)
        if !hasExplicitChannel, let inferredPerson = V2DraftParser.inferPersonName(from: item, explicitPerson: person) {
            if let existing = copy.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
                // Disambiguate single-word first name (e.g. "John" -> "Jordan Lee", "Mateo" -> "Mateo Silva")
                if !existing.contains(" "),
                   inferredPerson.lowercased().hasPrefix(existing.lowercased() + " ") {
                    copy.recipientName = inferredPerson
                }
            } else if copy.channelName == nil && copy.channel.isEmpty {
                copy.recipientName = inferredPerson
                copy.channel = "DM: \(inferredPerson)"
            }
        }

        // 3. Infer workspace from item.client, item.title, or notes if still empty
        if copy.workspace.isEmpty {
            let candidates = [item.client ?? "", combinedHints, item.title]
            for hay in candidates {
                let low = hay.lowercased()
                guard !low.isEmpty else { continue }
                if let known = V2SlackAccounts.allKnownWorkspaces.first(where: { ws in
                    ws.aliases.contains(where: { $0.count >= 4 && low.contains($0) })
                }) {
                    copy.workspace = known.displayName
                    break
                }
            }
        }

        return copy
    }

    private static func isExactConversationURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        if scheme == "slack" && (host == "channel" || host == "user") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let hasTeam = items.first(where: { $0.name == "team" })?.value?.isEmpty == false
            let hasID = items.first(where: { $0.name == "id" })?.value?.isEmpty == false
            return hasTeam && hasID
        }
        if scheme == "https" && (host == "slack.com" || host.hasSuffix(".slack.com")) {
            return url.path.contains("/archives/")
        }
        return false
    }

    /// Copies ONLY the clean Slack message body to the clipboard and opens the exact Slack workspace,
    /// channel, thread, or DM conversation in Slack Desktop (or web fallback).
    static func copyAndOpen(
        draft: V2EditableSlackDraft,
        item: TodoItem? = nil,
        person: String? = nil,
        onToast: @escaping @MainActor (String) -> Void
    ) {
        let messageText = draft.clipboardText
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(messageText, forType: .string)

        let enriched = enrich(draft: draft, item: item, person: person)
        let connected = V2SlackAccounts.shared.workspaces
        let localDeep = enriched.resolvedDeepLink(connectedWorkspaces: connected)
        let destLabel: String = {
            if let ch = enriched.channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !ch.isEmpty {
                return ch
            }
            if let r = enriched.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                return "DM with \(r)"
            }
            let h = enriched.displayHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            return h.isEmpty ? "Slack" : h
        }()
        let wsSuffix: String = {
            if let wsLabel = localDeep.workspaceLabel, !wsLabel.isEmpty {
                return " in \(wsLabel)"
            }
            return ""
        }()

        if isExactConversationURL(localDeep.url) {
            NSWorkspace.shared.open(localDeep.url)
            onToast("💬 Opened \(destLabel)\(wsSuffix) and copied message (⌘V to paste)")
            return
        }

        let resolvedWS = V2SlackAccounts.shared.resolveWorkspace(for: enriched)
        if let ws = resolvedWS.connected, V2SlackAccounts.shared.isUsable(ws) {
            onToast("💬 Message copied · opening \(destLabel) in \(ws.teamName)…")
            Task {
                let resolved = await V2SlackClient.shared.resolveOpenURL(draft: enriched, workspace: ws)
                await MainActor.run {
                    let targetURL = resolved ?? localDeep.url
                    NSWorkspace.shared.open(targetURL)
                    if resolved != nil {
                        onToast("💬 Opened \(destLabel) in \(ws.teamName) and copied message (⌘V to paste)")
                    } else {
                        onToast("💬 Opened \(ws.teamName) Slack and copied message (⌘V to paste)")
                    }
                }
            }
            return
        }

        NSWorkspace.shared.open(localDeep.url)
        if let wsLabel = localDeep.workspaceLabel, !wsLabel.isEmpty, !localDeep.needsWorkspaceSwitch {
            onToast("💬 Opened \(wsLabel) Slack and copied message (⌘V to paste)")
        } else {
            onToast("💬 Opened Slack and copied message (⌘V to paste)")
        }
    }
}
#endif
