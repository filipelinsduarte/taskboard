#if os(macOS)
import Foundation
import Shared

enum V2RouteKind: String, Sendable {
    case brain
    case terminal
    case grok
}

enum V2DecisionKind: String, Sendable {
    case sent
    case send
    case discard
    case revise
    case answered

    var notionLabel: String {
        switch self {
        case .sent: return "Already sent"
        case .send: return "Approved to send"
        case .discard: return "Discarded"
        case .revise: return "Revise"
        case .answered: return "Answered"
        }
    }

    var cliValue: String {
        switch self {
        case .answered: return "answer"
        default: return rawValue
        }
    }
}

struct V2AgentSessionInfo: Equatable, Sendable {
    var tty: String?
    var pid: Int32?
    var sessionID: String?

    var isEmpty: Bool {
        (tty?.isEmpty ?? true) && pid == nil && (sessionID?.isEmpty ?? true)
    }

    var notionLine: String? {
        var parts: [String] = []
        if let tty, !tty.isEmpty { parts.append("tty=\(tty)") }
        if let pid, pid > 0 { parts.append("pid=\(pid)") }
        if let sessionID, !sessionID.isEmpty { parts.append("session_id=\(sessionID)") }
        return parts.isEmpty ? nil : "Session: " + parts.joined(separator: " ")
    }

    var shortLabel: String? {
        if let tty, !tty.isEmpty {
            let shortTTY = tty.replacingOccurrences(of: "/dev/", with: "")
            if let pid, pid > 0 { return "\(shortTTY) · pid \(pid)" }
            return shortTTY
        }
        if let pid, pid > 0 { return "pid \(pid)" }
        if let sessionID, !sessionID.isEmpty { return String(sessionID.prefix(10)) }
        return nil
    }
}

struct V2OriginAgent: Equatable, Sendable {
    let name: String
    let kind: V2RouteKind
    let session: V2AgentSessionInfo?
    let fromNotionBody: Bool

    static let defaultAgentName = "Chief of Staff"

    static func isKnownAgent(_ raw: String, hasSession: Bool = false) -> Bool {
        if hasSession { return true }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let knownTokens = [
            "chief", "grok", "claude", "codex", "gemini", "agy", "antigravity",
            ".taskboard", "brain", "terminal", "cursor", "opencode", "aider"
        ]
        return knownTokens.contains(where: { lower.contains($0) })
    }

    static func normalizeAgentName(_ raw: String, hasSession: Bool = false) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isKnownAgent(trimmed, hasSession: hasSession) else {
            return defaultAgentName
        }
        return trimmed
    }

    /// Resolves the execution agent following TaskBoard v2's 4-tier priority:
    /// 1. Explicit "Source agent: <name>" (and optional "Session: ...") in Notion page body (or local notes/body).
    ///    Note: "TaskBoard Brain" is treated as a discovery/source origin; execution routes to "Chief of Staff" on Brain host.
    /// 2. Linked TaskStore session (`TaskSessionLink`).
    /// 3. "Source: .taskboard" marker in notes, proposed action, or Notion page body.
    /// 4. Fallback execution router -> "Chief of Staff" (`.brain`), while the card's origin chip preserves TaskBoard Brain / Slack / Email.
    static func resolve(
        item: TodoItem,
        sessionLink: TaskSessionLink?,
        bodySourceAgent: String? = nil,
        bodySession: V2AgentSessionInfo? = nil,
        bodyMentionsAlexBrain: Bool = false
    ) -> V2OriginAgent {
        let linkSession: V2AgentSessionInfo? = sessionLink.flatMap { link in
            let info = V2AgentSessionInfo(
                tty: link.tty?.trimmingCharacters(in: .whitespacesAndNewlines),
                pid: link.pid,
                sessionID: link.sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return info.isEmpty ? nil : info
        }

        // 1a. Explicit "Source agent:" from Notion page blocks (only if it's a known agent or has a session)
        if let bodyAgent = bodySourceAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !bodyAgent.isEmpty {
            let mergedSession = mergeSession(primary: bodySession, fallback: linkSession)
            let hasSession = mergedSession != nil || sessionLink != nil
            if isKnownAgent(bodyAgent, hasSession: hasSession) {
                let lowAgent = bodyAgent.lowercased()
                let isGrokSource = (lowAgent.contains("grok") || lowAgent.contains("taskboard brain")) && !hasSession
                let execName = isGrokSource ? defaultAgentName : bodyAgent
                return V2OriginAgent(
                    name: execName,
                    kind: classify(agentName: execName, hasSession: hasSession),
                    session: mergedSession,
                    fromNotionBody: true
                )
            }
        }

        // 1b. Explicit "Source agent:" in local item notes or proposedAction (pre-fetch hint)
        let localMeta = parseMetadata(fromLines: localTextLines(for: item))
        if let localAgent = localMeta.sourceAgent {
            let mergedSession = mergeSession(primary: localMeta.session, fallback: linkSession)
            let hasSession = mergedSession != nil || sessionLink != nil
            if isKnownAgent(localAgent, hasSession: hasSession) {
                let lowLocal = localAgent.lowercased()
                let isGrokSource = (lowLocal.contains("grok") || lowLocal.contains("taskboard brain")) && !hasSession
                let execName = isGrokSource ? defaultAgentName : localAgent
                return V2OriginAgent(
                    name: execName,
                    kind: classify(agentName: execName, hasSession: hasSession),
                    session: mergedSession,
                    fromNotionBody: false
                )
            }
        }

        // 2. TaskStore session link
        if let sessionLink {
            let toolName: String
            switch sessionLink.tool {
            case .claude: toolName = "Claude Code"
            case .codex: toolName = "Codex"
            }
            return V2OriginAgent(
                name: toolName,
                kind: .terminal,
                session: linkSession,
                fromNotionBody: false
            )
        }

        // 3. "Source: .taskboard" marker in notes, proposedAction, or Notion page body
        if bodyMentionsAlexBrain || localMeta.mentionsAlexBrain {
            return V2OriginAgent(
                name: ".taskboard",
                kind: .brain,
                session: nil,
                fromNotionBody: false
            )
        }

        // 4. Fallback execution router: even if a card originated from TaskBoard Brain / Slack / Email,
        // route execution through Chief of Staff on Brain host (faster local Claude/Gemini/Codex + brain-tools).
        // The source origin chip still displays TaskBoard Brain / Slack / Email so provenance stays crystal clear.
        let originLabel = item.displayOrigin.label
        let fallbackName: String = {
            if item.displayOrigin == .brainAgent {
                return defaultAgentName
            }
            return normalizeAgentName(originLabel, hasSession: false)
        }()
        return V2OriginAgent(
            name: fallbackName,
            kind: classify(agentName: fallbackName, hasSession: false),
            session: nil,
            fromNotionBody: false
        )
    }

    static func classify(agentName: String, hasSession: Bool) -> V2RouteKind {
        let lower = agentName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == ".taskboard" || lower == "brain" || lower.contains(".taskboard") || lower.contains("chief") {
            return .brain
        }
        if hasSession {
            return .terminal
        }
        let terminalTokens = [
            "claude", "codex", "gemini", "agy", "antigravity", "cursor", "opencode", "aider", "terminal"
        ]
        if terminalTokens.contains(where: { lower.contains($0) }) {
            return .terminal
        }
        return .grok
    }

    static func parseMetadata(fromLines lines: [String]) -> (sourceAgent: String?, session: V2AgentSessionInfo?, mentionsAlexBrain: Bool) {
        var foundAgent: String?
        var foundSession: V2AgentSessionInfo?
        var mentionsBrain = false

        for rawLine in lines {
            for subline in rawLine.components(separatedBy: .newlines) {
                let cleaned = subline
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "**", with: "")
                guard !cleaned.isEmpty else { continue }

                if !mentionsBrain, cleaned.range(of: #"(?i)\bsource\s*:\s*.taskboard\b"#, options: .regularExpression) != nil {
                    mentionsBrain = true
                }

                if foundAgent == nil,
                   let match = cleaned.wholeMatch(of: #/(?i)^source\s+agent\s*:\s*(.+)$/#) {
                    let value = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { foundAgent = value }
                    continue
                }

                if foundSession == nil,
                   let match = cleaned.wholeMatch(of: #/(?i)^session\s*:\s*(.+)$/#) {
                    let parsed = parseSessionLine(String(match.1))
                    if !parsed.isEmpty { foundSession = parsed }
                }
            }
        }
        return (foundAgent, foundSession, mentionsBrain)
    }

    static func parseSessionLine(_ value: String) -> V2AgentSessionInfo {
        var tty: String?
        var pid: Int32?
        var sessionID: String?

        if let m = value.firstMatch(of: #/(?i)\btty=([^\s,;]+)/#) {
            tty = String(m.1)
        }
        if let m = value.firstMatch(of: #/(?i)\bpid=(\d+)/#) {
            pid = Int32(m.1)
        }
        if let m = value.firstMatch(of: #/(?i)\b(?:session_id|session)=([^\s,;]+)/#) {
            sessionID = String(m.1)
        }
        return V2AgentSessionInfo(tty: tty, pid: pid, sessionID: sessionID)
    }

    private static func localTextLines(for item: TodoItem) -> [String] {
        var lines: [String] = []
        if let notes = item.notes { lines.append(notes) }
        if let proposed = item.proposedAction { lines.append(proposed) }
        return lines
    }

    private static func mergeSession(primary: V2AgentSessionInfo?, fallback: V2AgentSessionInfo?) -> V2AgentSessionInfo? {
        guard primary != nil || fallback != nil else { return nil }
        let merged = V2AgentSessionInfo(
            tty: (primary?.tty?.isEmpty == false ? primary?.tty : fallback?.tty),
            pid: primary?.pid ?? fallback?.pid,
            sessionID: (primary?.sessionID?.isEmpty == false ? primary?.sessionID : fallback?.sessionID)
        )
        return merged.isEmpty ? nil : merged
    }
}
#endif
