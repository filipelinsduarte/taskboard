import Foundation

package enum SessionAgent: String, CaseIterable, Sendable, Encodable {
    case claude = "Claude"
    case codex = "Codex"

    case gemini = "Gemini"
    case aider = "Aider"
    case cursor = "Cursor Agent"
    case grok = "Grok"

    private static let commands: [String: Self] = [
        "claude": .claude, "codex": .codex, "gemini": .gemini,
        "agy": .gemini, "antigravity": .gemini,
        "aider": .aider, "cursor-agent": .cursor, "grok": .grok, "grok-cli": .grok
    ]

    package static func detect(name: String, executable: String, script: String? = nil) -> Self? {
        if executable.contains("/.local/share/claude/versions/") { return .claude }
        if executable.lowercased().contains("/antigravity-cli/") { return .gemini }
        let basename = (executable as NSString).lastPathComponent.lowercased()
        let scriptName = script.map {
            (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        }
        return commands[name.lowercased()] ?? commands[basename] ?? scriptName.flatMap { commands[$0] }
    }

    package var icon: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "openai"
        case .gemini: return "gemini"
        case .grok: return "grok"
        case .aider, .cursor: return "ai"
        }
    }

    package var notificationName: String { self == .claude ? "Claude Code" : rawValue }
}

package struct AgentSession: Identifiable, Sendable, Encodable {
    package let id: String
    package let agent: SessionAgent
    package let startedAt: Date
    package let cwd: String
    package let inForeground: Bool
    package var title: String?
    package var lastActivity: Date?
    package var isWaiting = false
    package var agentName: String? = nil

    package init(id: String, agent: SessionAgent, startedAt: Date, cwd: String, inForeground: Bool,
                 title: String? = nil, lastActivity: Date? = nil, isWaiting: Bool = false,
                 agentName: String? = nil) {
        self.id = id
        self.agent = agent
        self.startedAt = startedAt
        self.cwd = cwd
        self.inForeground = inForeground
        self.title = title
        self.lastActivity = lastActivity
        self.isWaiting = isWaiting
        self.agentName = agentName
    }
}

package struct TerminalSession: Identifiable, Sendable, Encodable {
    package let id: UInt32
    package let host: String
    package let tty: String
    package let cwd: String
    package let command: String
    package let isIdle: Bool
    package let startedAt: Date
    package var agents: [AgentSession]
    package var hostBundleID: String? = nil

    package init(id: UInt32, host: String, tty: String, cwd: String, command: String,
                 isIdle: Bool, startedAt: Date, agents: [AgentSession], hostBundleID: String? = nil) {
        self.id = id
        self.host = host
        self.tty = tty
        self.cwd = cwd
        self.command = command
        self.isIdle = isIdle
        self.startedAt = startedAt
        self.agents = agents
        self.hostBundleID = hostBundleID
    }

    package func matches(_ link: TaskSessionLink) -> Bool {
        agents.contains { agent in
            guard agent.agent.rawValue.lowercased() == link.tool.rawValue,
                  let pid = agent.id.split(separator: ":").first.flatMap({ Int32($0) }) else { return false }
            return link.matches(tty: tty, pid: pid, started: agent.startedAt)
        }
    }

    package var about: String {
        agents.compactMap(\.title).first ?? (isIdle ? "Idle" : command)
    }

    package var runtimeStart: Date { agents.first?.startedAt ?? startedAt }
}
