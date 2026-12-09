#if os(macOS)
import AppKit
import Foundation
import Shared
import SwiftUI

// MARK: - Structured Draft Model for New Agents

struct V2NewAgentRoutineDraft: Codable, Equatable, Sendable {
    var name: String
    var schedule: String
}

struct V2NewAgentDraft: Codable, Equatable, Sendable {
    var name: String
    var role: String
    var summary: String
    var boundary: String
    var responsibilities: [String]
    var routines: [V2NewAgentRoutineDraft]
    var keywords: [String]
    var domains: [String]
    var connectors: [String]
    var skills: [String]
    var memory: [String]
    var defaultEngine: String

    enum CodingKeys: String, CodingKey {
        case name, role, summary, boundary, responsibilities, routines, keywords, domains, connectors, skills, memory
        case defaultEngine = "default_engine"
    }

    init(
        name: String = "",
        role: String = "",
        summary: String = "",
        boundary: String = "Drafts only. Never send emails, Slack messages, or external actions without Your explicit approval.",
        responsibilities: [String] = [],
        routines: [V2NewAgentRoutineDraft] = [],
        keywords: [String] = [],
        domains: [String] = [],
        connectors: [String] = ["Gmail", "Outlook", "Slack", "Notion", "Fireflies (Direct API)", "TaskBoard", "TaskBoard Brain MCP"],
        skills: [String] = [],
        memory: [String] = [],
        defaultEngine: String = "claude"
    ) {
        self.name = name
        self.role = role
        self.summary = summary
        self.boundary = boundary
        self.responsibilities = responsibilities
        self.routines = routines
        self.keywords = keywords
        self.domains = domains
        self.connectors = connectors
        self.skills = skills
        self.memory = memory
        self.defaultEngine = defaultEngine
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? c.decode(String.self, forKey: .name)) ?? ""
        self.role = (try? c.decode(String.self, forKey: .role)) ?? ""
        self.summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        self.boundary = (try? c.decode(String.self, forKey: .boundary))
            ?? "Drafts only. Never send emails, Slack messages, or external actions without Your explicit approval."
        self.responsibilities = (try? c.decode([String].self, forKey: .responsibilities)) ?? []
        self.routines = (try? c.decode([V2NewAgentRoutineDraft].self, forKey: .routines)) ?? []
        self.keywords = (try? c.decode([String].self, forKey: .keywords)) ?? []
        self.domains = (try? c.decode([String].self, forKey: .domains)) ?? []
        self.connectors = (try? c.decode([String].self, forKey: .connectors)) ?? [
            "Gmail", "Outlook", "Slack", "Notion", "Fireflies (Direct API)", "TaskBoard", "TaskBoard Brain MCP"
        ]
        self.skills = (try? c.decode([String].self, forKey: .skills)) ?? []
        self.memory = (try? c.decode([String].self, forKey: .memory)) ?? []
        self.defaultEngine = (try? c.decode(String.self, forKey: .defaultEngine)) ?? "claude"
    }

    nonisolated var slug: String {
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleaned = lowered
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return cleaned.isEmpty ? "custom-agent" : String(cleaned.prefix(48))
    }

    nonisolated var isValidToCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Parser, Persistence & Sync Service

enum V2CreateAgentBuilderService {
    struct CreatedAgentResult: Sendable {
        let id: String
        let slug: String
        let name: String
    }

    nonisolated static func extractDraft(from rawReply: String) -> (prose: String, draft: V2NewAgentDraft?) {
        let trimmed = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }

        if let match = trimmed.firstMatch(of: #/(?s)---AGENT_DRAFT_JSON---\s*(.*?)\s*---END_AGENT_DRAFT_JSON---/#) {
            let rawBlock = String(match.1)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let prose = trimmed.replacing(match.0, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = rawBlock.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(V2NewAgentDraft.self, from: data),
               !decoded.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (prose, decoded)
            }
            return (prose, nil)
        }
        return (trimmed, nil)
    }

    nonisolated static func renderAgentManual(_ draft: V2NewAgentDraft, id: String) -> String {
        let slug = draft.slug
        var lines: [String] = []
        lines.append("# \(draft.name) (`\(slug)`)")
        lines.append("")
        lines.append("- **Agent ID:** `\(id)`")
        lines.append("- **Primary Engine:** `\(draft.defaultEngine)`")
        lines.append("- **Outbound Sending:** `can_send = false` (Drafts only; NEVER send without Your explicit approval)")
        lines.append("")
        lines.append("## Mission & Role")
        lines.append(draft.role)
        if !draft.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            lines.append(draft.summary)
        }
        if !draft.boundary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            lines.append("## Boundary")
            lines.append(draft.boundary)
        }
        if !draft.responsibilities.isEmpty {
            lines.append("")
            lines.append("## Core Responsibilities")
            for item in draft.responsibilities {
                lines.append("- \(item)")
            }
        }
        if !draft.routines.isEmpty {
            lines.append("")
            lines.append("## Active Routines & Schedules")
            for r in draft.routines {
                lines.append("- **\(r.name):** \(r.schedule)")
            }
        }
        if !draft.memory.isEmpty {
            lines.append("")
            lines.append("## Standing Rules & Memory")
            for m in draft.memory {
                lines.append("- \(m)")
            }
        }
        lines.append("")
        lines.append("## TaskBoard Direct Access")
        lines.append("You have direct access to TaskBoard via the `taskboard` MCP server or CLI:")
        lines.append("- **List open TaskBoard tasks:** `taskboard-tools taskboard list --agent \(slug)`")
        lines.append("- **Read full card, draft & conversation:** `taskboard-tools taskboard get <task_id>`")
        lines.append("- **Create a TaskBoard card with draft:** `taskboard-tools taskboard create --title \"...\" --agent \(slug) --draft \"...\"`")
        lines.append("- **Update status or post a comment:** `taskboard-tools taskboard update <task_id> --status agent_review --comment \"...\" --agent \"\(draft.name)\"`")
        lines.append("- Always obey Drafts Only (never send email or Slack directly; prepare drafts in TaskBoard for explicit approval).")
        return lines.joined(separator: "\n") + "\n"
    }

    nonisolated static func saveNewAgent(
        _ draft: V2NewAgentDraft,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        syncRemote: Bool = true
    ) async throws -> CreatedAgentResult {
        let cleanName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            throw NSError(domain: "V2CreateAgent", code: 1, userInfo: [NSLocalizedDescriptionKey: "Agent name cannot be empty."])
        }
        let id = UUID().uuidString.lowercased()
        let slug = draft.slug
        let dateStamp: String = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: Date())
        }()

        // 1. Update ~/.config/taskos/agents.json (TaskBoard AgentDirectory source)
        let taskosURL = home.appendingPathComponent(".config/taskos/agents.json")
        try FileManager.default.createDirectory(at: taskosURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var taskosRoot: [String: Any] = (try? Data(contentsOf: taskosURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            ?? ["updatedAt": dateStamp, "architectureVersion": "2.0-unified", "universalToolAccess": true, "agents": []]

        var taskosAgents = (taskosRoot["agents"] as? [[String: Any]]) ?? []
        let summaryFull = draft.summary.isEmpty ? draft.role : draft.summary
        let newTaskosEntry: [String: Any] = [
            "id": id,
            "name": cleanName,
            "platform": "TaskBoard Brain",
            "role": draft.role + (draft.boundary.isEmpty ? "" : "\n\nBoundary: \(draft.boundary)"),
            "summary": summaryFull,
            "responsibilities": draft.responsibilities,
            "routines": draft.routines.map { ["name": $0.name, "schedule": $0.schedule] },
            "memory": draft.memory,
            "skills": draft.skills,
            "connectors": draft.connectors,
            "recentWork": ["\(dateStamp): Created via TaskBoard Create Agent builder."],
        ]
        taskosAgents.append(newTaskosEntry)
        taskosRoot["updatedAt"] = dateStamp
        taskosRoot["agents"] = taskosAgents
        let taskosData = try JSONSerialization.data(withJSONObject: taskosRoot, options: [.prettyPrinted, .sortedKeys])
        try taskosData.write(to: taskosURL, options: .atomic)

        // 2. Update ~/.taskboard/config/agents.json (local Brain + TaskMapper registry)
        let brainHome = BrainConfig.current.brainHome
        let brainConfigURL = brainHome.appendingPathComponent("config/agents.json")
        try? FileManager.default.createDirectory(at: brainConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var syncedBrainData: Data? = nil
        do {
            var brainRoot: [String: Any] = (try? Data(contentsOf: brainConfigURL))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                ?? ["version": 2, "updated": dateStamp, "agents": []]
            var brainAgents = (brainRoot["agents"] as? [[String: Any]]) ?? []
            var uniqueSlug = slug
            let existingSlugs = Set(brainAgents.compactMap { ($0["slug"] as? String)?.lowercased() })
            if existingSlugs.contains(uniqueSlug) {
                uniqueSlug = "\(slug)-\(String(id.prefix(4)))"
            }
            let normalizedConnectors = draft.connectors.map {
                $0.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            }.filter { !$0.isEmpty }
            let newBrainEntry: [String: Any] = [
                "id": id,
                "name": cleanName,
                "slug": uniqueSlug,
                "kind": "specialist",
                "platform": "TaskBoard Brain",
                "role": draft.role,
                "domains": draft.domains.isEmpty ? [cleanName.lowercased()] : draft.domains,
                "keywords": draft.keywords.isEmpty ? [cleanName.lowercased()] : draft.keywords,
                "connectors": normalizedConnectors.isEmpty ? ["gmail", "outlook", "slack", "notion", "taskboard_mcp"] : normalizedConnectors,
                "default_engine": draft.defaultEngine.isEmpty ? "auto" : draft.defaultEngine,
                "can_send": false,
                "manual_path": "agents/\(uniqueSlug).md",
                "notes": summaryFull,
            ]
            brainAgents.append(newBrainEntry)
            brainRoot["updated"] = dateStamp
            brainRoot["agents"] = brainAgents
            let brainData = try JSONSerialization.data(withJSONObject: brainRoot, options: [.prettyPrinted, .sortedKeys])
            try brainData.write(to: brainConfigURL, options: .atomic)
            syncedBrainData = brainData

            // 3. Write ~/.taskboard/agents/<slug>.md
            let manualURL = brainHome.appendingPathComponent("agents/\(uniqueSlug).md")
            try? FileManager.default.createDirectory(at: manualURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let manualText = renderAgentManual(draft, id: id)
            try? manualText.write(to: manualURL, atomically: true, encoding: .utf8)

            // 4. Mirror to optional remote Brain host when configured
            if syncRemote && BrainConfig.current.remoteEnabled, let syncedBrainData {
                let capturedSlug = uniqueSlug
                let capturedManual = manualText
                Task.detached(priority: .utility) {
                    BrainTransport.mirrorBrainFileIfRemote(relativePath: "config/agents.json", data: syncedBrainData)
                    if let manualData = capturedManual.data(using: .utf8) {
                        BrainTransport.mirrorBrainFileIfRemote(relativePath: "agents/\(capturedSlug).md", data: manualData)
                    }
                }
            }
        }

        return CreatedAgentResult(id: id, slug: slug, name: cleanName)
    }

    // MARK: - Self-Test

    nonisolated static func selfTest() -> [String] {
        var failures: [String] = []
        let sampleReply = """
        Great, I put together a Finance Controller agent blueprint for you. Review the preview on the right or tell me what to tweak.

        ---AGENT_DRAFT_JSON---
        {
          "name": "Finance Controller",
          "role": "Monitors Stripe MRR, overdue invoices, and weekly cashflow summaries.",
          "summary": "Read-only finance specialist across Stripe, Gmail, and Outlook invoices.",
          "boundary": "Read-only finance. Never change Stripe, pay invoices, or send dunning emails.",
          "responsibilities": ["Flag past-due retainers every Monday", "Track contractor invoices"],
          "routines": [{"name": "Weekly cashflow brief", "schedule": "Mondays at 9:00"}],
          "keywords": ["stripe", "cashflow", "invoice", "mrr", "xero"],
          "domains": ["finance", "billing"],
          "connectors": ["Stripe (Read-Only)", "Gmail", "Outlook", "Notion", "TaskBoard"],
          "skills": ["Read-only finance rollups"],
          "memory": ["Never touch Legacy Project Stripe account."],
          "default_engine": "claude"
        }
        ---END_AGENT_DRAFT_JSON---
        """
        let extracted = extractDraft(from: sampleReply)
        guard let draft = extracted.draft else {
            failures.append("V2CreateAgentBuilderService: failed to extract AGENT_DRAFT_JSON")
            return failures
        }
        if draft.name != "Finance Controller" || draft.slug != "finance-controller" {
            failures.append("V2CreateAgentBuilderService: unexpected name/slug (\(draft.name) / \(draft.slug))")
        }
        if extracted.prose.contains("AGENT_DRAFT_JSON") {
            failures.append("V2CreateAgentBuilderService: prose leaked raw JSON marker")
        }
        if draft.routines.count != 1 || draft.keywords.count != 5 {
            failures.append("V2CreateAgentBuilderService: routines or keywords count mismatch")
        }
        return failures
    }
}

// MARK: - Centered Create Agent Chatbot Modal

private struct V2CreateAgentTurn: Identifiable, Equatable {
    let id: String
    let isUser: Bool
    let text: String
    let timestampLabel: String
}

struct V2CreateAgentModalOverlay: View {
    let existingAgentNames: [String]
    let onCreated: (_ agentID: String, _ agentName: String) -> Void
    let onClose: () -> Void

    @AppStorage(V2ChatModelOption.storageKey) private var selectedModelRaw = V2ChatModelOption.claudeSonnet46.rawValue
    @State private var turns: [V2CreateAgentTurn] = []
    @State private var draft: V2NewAgentDraft? = nil
    @State private var inputText: String = ""
    @State private var composerFocused: Bool = false
    @State private var composerFocusNonce: Int = 1
    @State private var composerHeight: CGFloat = 38
    @State private var sending: Bool = false
    @State private var saving: Bool = false
    @State private var errorMessage: String? = nil
    @State private var escapeMonitor: Any? = nil

    private var activeModel: V2ChatModelOption {
        V2ChatModelOption(storedRawValue: selectedModelRaw)
    }

    private let starterIdeas: [(title: String, prompt: String)] = [
        ("Finance & Billing Ops", "Create a Finance & Billing Ops agent that watches Stripe, Gmail, and Outlook for invoices, overdue retainers, and prepares a Monday 9am cashflow summary. Strictly read-only, never pays or sends emails."),
        ("PR & Podcast Outreach", "Create a PR & Podcast Outreach agent that finds AI marketing podcasts, journalist requests, and speaking opps for Acme Analytics and drafts pitches for my review."),
        ("Analytics & Funnel Watch", "Create an Analytics & Attribution agent that monitors GA4, PostHog, and Acme Analytics signups, flags traffic or conversion drops early, and reports weekly."),
        ("Client Onboarding Specialist", "Create a Client Onboarding agent that prepares kickoff checklists, access requests, and Day 1/7/14 check-in drafts whenever a new client signs.")
    ]

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = min(960, max(720, proxy.size.width - 96))
            let cardHeight = min(660, max(500, proxy.size.height - 80))
            let shape = RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous)

            ZStack {
                V2Theme.modalBackdrop
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !saving { onClose() }
                    }

                VStack(spacing: 0) {
                    modalHeader
                    Rectangle().fill(V2Theme.border).frame(height: 1)

                    HStack(spacing: 0) {
                        chatbotColumn
                            .frame(width: cardWidth * 0.52)
                        Rectangle().fill(V2Theme.border).frame(width: 1)
                        blueprintPreviewColumn
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: cardWidth, height: cardHeight)
                .background(V2Theme.surface)
                .clipShape(shape)
                .overlay(shape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                .shadow(color: V2Theme.modalShadow, radius: 24, y: 10)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .onAppear {
            installEscapeMonitor()
        }
        .onDisappear {
            if let escapeMonitor {
                NSEvent.removeMonitor(escapeMonitor)
                self.escapeMonitor = nil
            }
        }
    }

    private var modalHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(V2Theme.focusBlue.opacity(0.12))
                    .frame(width: 30, height: 30)
                Image(systemName: "plus.bubble.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("Create Agent")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("Explain what you want to create and refine it conversationally before saving")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.textSecondary)
            }

            Spacer()

            V2IconCircleButton(
                systemImage: "xmark",
                size: 30,
                iconSize: 12,
                helpText: "Close (Esc)"
            ) {
                if !saving { onClose() }
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
        .background(V2Theme.surface)
    }

    // MARK: - Left Column: Conversational Builder Chatbot

    private var chatbotColumn: some View {
        let canSend = !sending && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if turns.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Tell me about the agent you want to add to your team. What should it watch, prepare, or automate? I will draft its role, routines, auto-routing keywords, and tools live on the right.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(3.5)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("QUICK STARTERS")
                                    .font(.system(size: 10, weight: .semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .padding(.top, 4)

                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(starterIdeas, id: \.title) { idea in
                                        Button {
                                            sendBuilderMessage(idea.prompt)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(V2Theme.focusBlue)
                                                Text(idea.title)
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundStyle(V2Theme.textPrimary)
                                                Spacer()
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(V2Theme.textTertiary)
                                            }
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 8.5)
                                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        } else {
                            ForEach(turns) { turn in
                                if turn.isUser {
                                    HStack {
                                        Spacer(minLength: 36)
                                        Text(turn.text)
                                            .font(.system(size: 13))
                                            .foregroundStyle(V2Theme.textPrimary)
                                            .lineSpacing(3.5)
                                            .textSelection(.enabled)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                    }
                                } else {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            V2AgentAvatarView(agentName: "Chief of Staff", size: 18)
                                            Text("Agent Builder")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(V2Theme.textSecondary)
                                            Text("· \(turn.timestampLabel)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                        V2StructuredChatBody(rawProse: turn.text, agentName: "Chief of Staff", compact: true)
                                    }
                                }
                            }

                            if sending {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.mini).tint(V2Theme.focusBlue)
                                    Text("Designing agent blueprint...")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(V2Theme.textSecondary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                        }

                        if let errorMessage, !errorMessage.isEmpty {
                            Text(errorMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.dangerRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Color.clear.frame(height: 1).id("create-agent-bottom")
                    }
                    .padding(18)
                }
                .onChange(of: turns.count) { _, _ in
                    withAnimation(V2Theme.snappy) {
                        proxy.scrollTo("create-agent-bottom", anchor: .bottom)
                    }
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Bottom chat composer
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topLeading) {
                    V2MultilineComposer(
                        text: $inputText,
                        isFocused: $composerFocused,
                        focusNonce: composerFocusNonce,
                        isEnabled: !sending && !saving,
                        minHeight: 38,
                        maxHeight: 110,
                        measuredHeight: $composerHeight,
                        onSubmit: {
                            if canSend { sendBuilderMessage(inputText) }
                        }
                    )
                    .frame(height: max(38, composerHeight))

                    if inputText.isEmpty {
                        Text(draft == nil ? "Describe the agent you want to create..." : "Ask to tweak role, routines, keywords, or tools...")
                            .font(.system(size: 13))
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.leading, 9)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                    }
                }

                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        V2ModelLogoView(icon: activeModel.sourceIcon, size: 12)
                        Text(activeModel.shortLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .padding(.leading, 6)

                    Spacer()

                    Button {
                        if canSend { sendBuilderMessage(inputText) }
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSend ? V2Theme.focusBlue : V2Theme.surfaceSubtle)
                                .frame(width: 28, height: 28)
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(canSend ? Color.white : V2Theme.textTertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 3)
            }
            .padding(8)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(composerFocused ? V2Theme.focusBlue.opacity(0.8) : V2Theme.borderStrong, lineWidth: 1)
            )
            .padding(14)
        }
        .background(V2Theme.surface)
    }

    // MARK: - Right Column: Live Blueprint Preview + Create CTA

    private var blueprintPreviewColumn: some View {
        VStack(spacing: 0) {
            if let current = draft {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 11) {
                            V2AgentAvatarView(agentName: current.name.isEmpty ? "New Agent" : current.name, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                TextField("Agent name", text: Binding(
                                    get: { draft?.name ?? "" },
                                    set: { draft?.name = $0 }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(V2Theme.textPrimary)

                                HStack(spacing: 6) {
                                    Text("TaskBoard Brain + TaskBoard Brain")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(V2Theme.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(V2Theme.surface, in: Capsule())
                                        .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))

                                    Text(current.defaultEngine)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                            }
                            Spacer()
                        }

                        previewBlock(title: "ROLE & MISSION") {
                            Text(current.role)
                                .font(.system(size: 12.5))
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3)
                            if !current.summary.isEmpty && current.summary != current.role {
                                Text(current.summary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(3)
                                    .padding(.top, 2)
                            }
                        }

                        if !current.boundary.isEmpty {
                            previewBlock(title: "GUARDRAIL & BOUNDARY") {
                                Text(current.boundary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.revisionOrange)
                                    .lineSpacing(2.5)
                            }
                        }

                        if !current.responsibilities.isEmpty {
                            previewBlock(title: "RESPONSIBILITIES") {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(current.responsibilities.enumerated()), id: \.offset) { _, resp in
                                        HStack(alignment: .top, spacing: 7) {
                                            Circle().fill(V2Theme.textTertiary).frame(width: 4, height: 4).padding(.top, 6)
                                            Text(resp)
                                                .font(.system(size: 12))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                            }
                        }

                        if !current.routines.isEmpty {
                            previewBlock(title: "SCHEDULED ROUTINES") {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(current.routines.enumerated()), id: \.offset) { _, r in
                                        VStack(alignment: .leading, spacing: 1.5) {
                                            Text(r.name)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Text(r.schedule)
                                                .font(.system(size: 11))
                                                .foregroundStyle(V2Theme.textSecondary)
                                        }
                                        .padding(8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                }
                            }
                        }

                        if !current.keywords.isEmpty {
                            previewBlock(title: "AUTO-ROUTING KEYWORDS") {
                                V2FlowLayout(spacing: 5, lineSpacing: 5) {
                                    ForEach(current.keywords, id: \.self) { kw in
                                        V2Chip(text: kw, color: V2Theme.textSecondary, background: V2Theme.chipFill, border: V2Theme.border)
                                    }
                                }
                            }
                        }

                        if !current.connectors.isEmpty {
                            previewBlock(title: "TOOLS & CONNECTORS") {
                                V2FlowLayout(spacing: 5, lineSpacing: 5) {
                                    ForEach(current.connectors, id: \.self) { conn in
                                        V2Chip(text: conn, color: V2Theme.textSecondary, background: V2Theme.chipFill, border: V2Theme.border, systemImage: "link")
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)
                }
                .background(V2Theme.windowBackground)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text("Live Agent Preview")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("Start chatting on the left and your new agent's role, routines, auto-routing keywords, and TaskBoard connectors will assemble live right here.")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(V2Theme.windowBackground)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 10) {
                V2SecondaryButton(title: "Cancel", compact: true, disabled: saving) {
                    onClose()
                }
                Spacer()
                V2PrimaryButton(
                    title: saving ? "Creating..." : "Create Agent",
                    systemImage: "checkmark",
                    disabled: saving || !(draft?.isValidToCreate ?? false)
                ) {
                    commitCreateAgent()
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(V2Theme.surface)
        }
    }

    private func previewBlock<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func sendBuilderMessage(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sending else { return }

        let ts = V2ConnectionsHelper.localShortTime(Date())
        let priorHistory: [V2LocalChatMessage] = turns.suffix(10).map { t in
            V2LocalChatMessage(id: t.id, ts: t.timestampLabel, role: t.isUser ? "alex" : "assistant", text: t.text, modelLabel: nil)
        }
        turns.append(V2CreateAgentTurn(id: "u-\(UUID().uuidString)", isUser: true, text: trimmed, timestampLabel: ts))
        inputText = ""
        errorMessage = nil
        sending = true

        let currentDraftSnapshot = draft
        let rosterNames = existingAgentNames
        let modelToUse = activeModel

        Task { @MainActor in
            do {
                let rawReply = try await V2GeminiChatService.shared.sendCreateAgentChat(
                    userMessage: trimmed,
                    history: priorHistory,
                    currentDraft: currentDraftSnapshot,
                    existingAgentNames: rosterNames,
                    chatModel: modelToUse
                )
                let parsed = V2CreateAgentBuilderService.extractDraft(from: rawReply)
                if let nextDraft = parsed.draft {
                    withAnimation(V2Theme.snappy) {
                        draft = nextDraft
                    }
                }
                let shownProse = parsed.prose.isEmpty
                    ? "I updated the agent blueprint on the right. Let me know any adjustments or click Create Agent when ready."
                    : parsed.prose
                turns.append(
                    V2CreateAgentTurn(
                        id: "a-\(UUID().uuidString)",
                        isUser: false,
                        text: shownProse,
                        timestampLabel: V2ConnectionsHelper.localShortTime(Date())
                    )
                )
                sending = false
            } catch {
                sending = false
                errorMessage = V2PlainText.friendlyError(error)
            }
        }
    }

    private func commitCreateAgent() {
        guard let currentDraft = draft, currentDraft.isValidToCreate, !saving else { return }
        saving = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let created = try await V2CreateAgentBuilderService.saveNewAgent(currentDraft)
                saving = false
                onCreated(created.id, created.name)
            } catch {
                saving = false
                errorMessage = V2PlainText.friendlyError(error)
            }
        }
    }

    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            if !saving {
                onClose()
                return nil
            }
            return event
        }
    }
}
#endif
