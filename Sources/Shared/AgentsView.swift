#if os(macOS)
import AppKit
import SwiftUI

package struct LiveAgentSession: Identifiable, Equatable, Sendable {
    package let id: String
    let tool: String
    let project: String
    let status: String
    let agentName: String?
    let applicationPID: pid_t?

    package init(id: String, tool: String, project: String, status: String,
                 agentName: String? = nil, applicationPID: pid_t? = nil) {
        self.id = id
        self.tool = tool
        self.project = project
        self.status = status
        self.agentName = agentName
        self.applicationPID = applicationPID
    }

    package static func terminals(_ sessions: [TerminalSession]) -> [Self] {
        var seen = Set<String>()
        return sessions.flatMap(\.agents).compactMap { agent in
            guard [.claude, .codex, .gemini].contains(agent.agent), seen.insert(agent.id).inserted else { return nil }
            let project = agent.cwd.isEmpty ? "Terminal" : (agent.cwd as NSString).lastPathComponent
            return Self(id: agent.id, tool: agent.agent.rawValue, project: project,
                        status: agent.isWaiting ? "Waiting" : "Running", agentName: agent.agentName)
        }
    }

    private static let desktopTools = ["com.openai.chat": "ChatGPT", "com.openai.codex": "Codex",
                                       "com.anthropic.claudefordesktop": "Claude"]

    private static func desktopTool(_ app: NSRunningApplication) -> String? {
        guard let id = app.bundleIdentifier, let tool = desktopTools[id] else { return nil }
        // Some ChatGPT builds use the Codex bundle identifier.
        return app.localizedName == "ChatGPT" ? "ChatGPT" : tool
    }

    @MainActor static func desktop() -> [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let tool = desktopTool(app) else { return nil }
            return Self(id: "desktop-\(app.processIdentifier)", tool: tool, project: "Desktop app",
                        status: "Open", applicationPID: app.processIdentifier)
        }
    }

    @MainActor func focus(completion: @escaping (Error?) -> Void) {
        if let applicationPID {
            guard let app = NSRunningApplication(processIdentifier: applicationPID),
                  Self.desktopTool(app) == tool else {
                completion(TaskStoreError.missing)
                return
            }
            app.unhide()
            completion(app.activate() ? nil : TaskStoreError.unavailable)
        } else {
            TaskSessionRoute.openLiveSession(id, completion: completion)
        }
    }
}

private actor AgentsSampler {
    private let process = ProcessService()
    private let context = SessionContextService()

    func terminals() -> [LiveAgentSession]? {
        guard let snapshot = process.snapshot() else { return nil }
        return LiveAgentSession.terminals(context.enrich(snapshot.sessions))
    }
}

package struct AgentsView: View {
    package var query: String
    private let terminalSessions: [LiveAgentSession]?
    private let fixture: Bool
    private let openNativeProfile: ((AgentDefinition) -> Void)?
    @State private var definitions: [AgentDefinition] = []
    @State private var sessions: [LiveAgentSession] = []
    @State private var desktopSessions: [LiveAgentSession] = []
    @State private var focusFailed = false
    @State private var sampler = AgentsSampler()

    package init(query: String = "", terminalSessions: [LiveAgentSession]? = nil,
                 snapshotDefinitions: [AgentDefinition]? = nil,
                 openNativeProfile: ((AgentDefinition) -> Void)? = nil) {
        self.query = query
        self.openNativeProfile = openNativeProfile
        self.terminalSessions = terminalSessions
        fixture = snapshotDefinitions != nil
        _definitions = State(initialValue: snapshotDefinitions ?? [])
    }

    private var live: [LiveAgentSession] { (terminalSessions ?? sessions) + desktopSessions }
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    package var body: some View {
        let visibleSessions = live.filter { includes($0.tool, $0.project, $0.status, $0.agentName ?? "") }
        let groups = Dictionary(grouping: definitions.filter { includes($0.name, $0.platform, $0.role) }, by: \.platform)
        Group {
            if openNativeProfile != nil {
                List { entries(visibleSessions, groups: groups) }
                    .listStyle(.inset)
            } else {
                VStack(alignment: .leading, spacing: PanelStyle.spacing) {
                    entries(visibleSessions, groups: groups)
                }
            }
        }

        .task {
            guard !fixture else { return }
            // Poll the registry while visible so atomic replacements and newly created files are picked up.
            while !Task.isCancelled {
                let updated = await Task.detached(priority: .utility) { AgentDirectory.load() }.value
                if updated != definitions { definitions = updated }
                let desktop = LiveAgentSession.desktop()
                if desktop != desktopSessions { desktopSessions = desktop }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .task {
            guard !fixture, terminalSessions == nil else { return }
            while !Task.isCancelled {
                if let terminal = await sampler.terminals(), terminal != sessions { sessions = terminal }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .alert("Session could not be focused", isPresented: $focusFailed) { Button("OK") {} }
    }

    @ViewBuilder
    private func entries(_ visibleSessions: [LiveAgentSession], groups: [String: [AgentDefinition]]) -> some View {
        if !visibleSessions.isEmpty || search.isEmpty {
            group("Live sessions", count: visibleSessions.count) {
                if visibleSessions.isEmpty { secondary("No live sessions") }
                ForEach(visibleSessions) { session in
                    Button {
                        session.focus { error in
                            if error != nil { Task { @MainActor in focusFailed = true } }
                        }
                    } label: {
                        row(session.project, tool: session.tool, detail: session.agentName,
                            status: session.status, isLink: true)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityHint("Focus session")
                    .contextMenu {
                        if let agent = definitions.first(where: {
                            $0.matches(platform: session.tool, agentName: session.agentName)
                        }) {
                            Button("Open agent details") { openProfile(agent) }
                        }
                    }
                }
            }
        }
        ForEach(platforms(in: groups), id: \.self) { platform in
            let agents = groups[platform, default: []]
            group(platform, count: agents.count) {
                ForEach(agents) { agent in
                    let running = live.contains { agent.matches(platform: $0.tool, agentName: $0.agentName) }
                    Button {
                        openProfile(agent)
                    } label: {
                        row(agent.name, tool: agent.platform, detail: agent.role,
                            status: running ? "Running" : nil)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                }
            }
        }
        if groups.isEmpty && visibleSessions.isEmpty {
            secondary(search.isEmpty ? "No agents found" : "No agents or sessions match your search.")
        }
    }

    private func openProfile(_ agent: AgentDefinition) {
        if let openNativeProfile {
            openNativeProfile(agent)
            return
        }
        GlassWindow.open(id: "agent:" + agent.id, title: agent.name,
                         size: CGSize(width: 720, height: 640),
                         minimum: CGSize(width: 580, height: 430), frameName: "AgentDetail") { _ in
            AgentDetailView(agent: agent)
        }
    }

    private func includes(_ values: String...) -> Bool {
        search.isEmpty || values.contains { $0.localizedStandardContains(search) }
    }

    @ViewBuilder
    private func group<Content: View>(_ name: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        if openNativeProfile != nil {
            Section {
                content()
            } header: {
                HStack {
                    Text(name)
                    Spacer()
                    Text(count.formatted()).foregroundStyle(.secondary)
                }
            }
        } else {
            panelGroup(name, count: count, content: content)
        }
    }

    private func panelGroup<Content: View>(_ name: String, count: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.unit) {
            HStack {
                PanelSectionHeader(title: name)
                Spacer()
                Text(count.formatted()).glassCapsule().accessibilityLabel("\(count) entries")
            }
            content()
        }
        .padding(DesignSystem.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ControlCenterCard())
    }

    @ViewBuilder
    private func row(_ name: String, tool: String, detail: String?, status: String?, isLink: Bool = false) -> some View {
        if openNativeProfile != nil {
            HStack(spacing: 10) {
                SourceIconView(SourceIcon(source: tool))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).fontWeight(.medium)
                    Text([tool, detail].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let status { Text(status).foregroundStyle(.secondary) }
                Image(systemName: isLink ? "arrow.up.right" : "chevron.right")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        } else {
            panelRow(name, tool: tool, detail: detail, status: status, isLink: isLink)
        }
    }

    private func panelRow(_ name: String, tool: String, detail: String?, status: String?, isLink: Bool) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.compact) {
            HStack(spacing: DesignSystem.unit) {
                SourceIconView(SourceIcon(source: tool))
                Text(name).font(PanelStyle.row).foregroundStyle(PanelStyle.primaryText)
                    .lineLimit(1).layoutPriority(1).help(name)
                Spacer(minLength: 0)
                if isLink {
                    Image(systemName: "arrow.up.right").font(PanelStyle.secondary)
                } else {
                    platformBadge(tool)
                }
            }
            HStack(spacing: DesignSystem.compact) {
                if isLink { platformBadge(tool) }
                if let detail { secondary(detail).lineLimit(1).help(detail) }
                Spacer(minLength: 0)
                if let status { Text(status).glassCapsule().fixedSize() }
            }
        }
        .padding(DesignSystem.unit)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(PanelStyle.primaryText)
        .background(PanelStyle.lightFill, in: PanelStyle.itemShape)
        .contentShape(PanelStyle.itemShape)
        .accessibilityElement(children: .combine)
    }

    private func platformBadge(_ tool: String) -> some View {
        HStack(spacing: DesignSystem.compact) {
            SourceIconView(SourceIcon(source: tool))
            Text(tool)
        }
        .glassCapsule().fixedSize()
    }

    @ViewBuilder
    private func secondary(_ label: String) -> some View {
        if openNativeProfile != nil {
            Text(label).foregroundStyle(.secondary)
        } else {
            Text(label).font(PanelStyle.secondary).foregroundStyle(PanelStyle.secondaryText).panelTextShadow()
        }
    }

    private func platforms(in groups: [String: [AgentDefinition]]) -> [String] {
        let order = ["TaskBoard Brain", "Claude", "Codex", "Gemini"]
        return order.filter { groups[$0] != nil } + groups.keys.filter { !order.contains($0) }.sorted()
    }
}
#endif
