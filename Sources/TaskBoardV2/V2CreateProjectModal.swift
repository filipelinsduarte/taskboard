#if os(macOS)
import AppKit
import Foundation
import Shared
import SwiftUI

// MARK: - Structured Draft Model for Conversational Project Builder

struct V2NewProjectGoalDraft: Codable, Equatable, Identifiable, Sendable {
    var id: String = UUID().uuidString
    var title: String
    var targetDate: String
    var ownerAgent: String
    var metric: String
    var nextStep: String

    enum CodingKeys: String, CodingKey {
        case title, metric
        case targetDate = "target_date"
        case ownerAgent = "owner_agent"
        case nextStep = "next_step"
    }

    init(
        title: String = "",
        targetDate: String = "",
        ownerAgent: String = "",
        metric: String = "",
        nextStep: String = ""
    ) {
        self.title = title
        self.targetDate = targetDate
        self.ownerAgent = ownerAgent
        self.metric = metric
        self.nextStep = nextStep
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID().uuidString
        self.title = (try? c.decode(String.self, forKey: .title)) ?? ""
        self.targetDate = (try? c.decode(String.self, forKey: .targetDate)) ?? ""
        self.ownerAgent = (try? c.decode(String.self, forKey: .ownerAgent)) ?? ""
        self.metric = (try? c.decode(String.self, forKey: .metric)) ?? ""
        self.nextStep = (try? c.decode(String.self, forKey: .nextStep)) ?? ""
    }
}

struct V2NewProjectDraft: Codable, Equatable, Sendable {
    var name: String
    var summary: String
    var color: String
    var icon: String
    var autonomyLevel: V2ProjectAutonomyLevel
    var autonomyNotes: String
    var leadAgent: String
    var teamAgents: [String]
    var checkinCadence: V2ProjectCadence
    var pushToBrainAgentMobile: Bool
    var keywords: [String]
    var clients: [String]
    var repos: [String]
    var goals: [V2NewProjectGoalDraft]

    enum CodingKeys: String, CodingKey {
        case name, summary, color, icon, keywords, clients, repos, goals
        case autonomyLevel = "autonomy_level"
        case autonomyNotes = "autonomy_notes"
        case leadAgent = "lead_agent"
        case teamAgents = "team_agents"
        case checkinCadence = "checkin_cadence"
        case pushToBrainAgentMobile = "push_to_brainagent_mobile"
    }

    init(
        name: String = "",
        summary: String = "",
        color: String = "blue",
        icon: String = "sparkles",
        autonomyLevel: V2ProjectAutonomyLevel = .l1,
        autonomyNotes: String = "",
        leadAgent: String = "Chief of Staff",
        teamAgents: [String] = ["Chief of Staff"],
        checkinCadence: V2ProjectCadence = .daily,
        pushToBrainAgentMobile: Bool = true,
        keywords: [String] = [],
        clients: [String] = [],
        repos: [String] = [],
        goals: [V2NewProjectGoalDraft] = []
    ) {
        self.name = name
        self.summary = summary
        self.color = color
        self.icon = icon
        self.autonomyLevel = autonomyLevel
        self.autonomyNotes = autonomyNotes
        self.leadAgent = leadAgent
        self.teamAgents = teamAgents
        self.checkinCadence = checkinCadence
        self.pushToBrainAgentMobile = pushToBrainAgentMobile
        self.keywords = keywords
        self.clients = clients
        self.repos = repos
        self.goals = goals
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? c.decode(String.self, forKey: .name)) ?? ""
        self.summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        self.color = (try? c.decode(String.self, forKey: .color)) ?? "blue"
        self.icon = (try? c.decode(String.self, forKey: .icon)) ?? "sparkles"
        if let rawLvl = try? c.decode(String.self, forKey: .autonomyLevel),
           let parsed = V2ProjectAutonomyLevel(rawValue: rawLvl.uppercased()) {
            self.autonomyLevel = parsed
        } else {
            self.autonomyLevel = .l1
        }
        self.autonomyNotes = (try? c.decode(String.self, forKey: .autonomyNotes)) ?? ""
        self.leadAgent = (try? c.decode(String.self, forKey: .leadAgent)) ?? "Chief of Staff"
        self.teamAgents = (try? c.decode([String].self, forKey: .teamAgents)) ?? [self.leadAgent]
        if let rawCad = try? c.decode(String.self, forKey: .checkinCadence),
           let parsed = V2ProjectCadence(rawValue: rawCad.lowercased()) {
            self.checkinCadence = parsed
        } else {
            self.checkinCadence = .daily
        }
        self.pushToBrainAgentMobile = (try? c.decode(Bool.self, forKey: .pushToBrainAgentMobile)) ?? true
        self.keywords = (try? c.decode([String].self, forKey: .keywords)) ?? []
        self.clients = (try? c.decode([String].self, forKey: .clients)) ?? []
        self.repos = (try? c.decode([String].self, forKey: .repos)) ?? []
        self.goals = (try? c.decode([V2NewProjectGoalDraft].self, forKey: .goals)) ?? []
    }

    nonisolated var isValidToCreate: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum V2CreateProjectBuilderService {
    nonisolated static func extractDraft(from rawReply: String) -> (prose: String, draft: V2NewProjectDraft?) {
        let trimmed = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }

        if let match = trimmed.firstMatch(of: #/(?s)---PROJECT_DRAFT_JSON---\s*(.*?)\s*---END_PROJECT_DRAFT_JSON---/#) {
            let rawBlock = String(match.1)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let prose = trimmed.replacing(match.0, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = rawBlock.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(V2NewProjectDraft.self, from: data),
               !decoded.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (prose, decoded)
            }
            return (prose, nil)
        }
        return (trimmed, nil)
    }
}

// MARK: - Conversational Create Project Modal Overlay

private struct V2CreateProjectChatTurn: Identifiable, Equatable {
    let id = UUID()
    let isUser: Bool
    let text: String
}

struct V2CreateProjectModalOverlay: View {
    let projectsStore: V2ProjectsStore
    let availableAgents: [String]
    let onDismiss: () -> Void
    let onCreated: (V2Project) -> Void

    @State private var turns: [V2CreateProjectChatTurn] = [
        V2CreateProjectChatTurn(
            isUser: false,
            text: "Tell me about the project or objective you want to run. Mention what you want achieved, which agents should help, and how much autonomy they should have (defaults to **L1 Proactive Drafts**), and I will build the blueprint live on the right."
        )
    ]
    @State private var inputText: String = ""
    @State private var isSending: Bool = false
    @State private var errorMessage: String? = nil
    @State private var draft: V2NewProjectDraft = V2NewProjectDraft()
    @State private var newGoalTitle: String = ""
    @State private var keywordsText: String = ""
    @State private var reposText: String = ""
    @FocusState private var composerFocused: Bool

    private let starterPrompts: [(label: String, prompt: String)] = [
        ("New Product / Launch", "I want to launch a new project with clear weekly milestones, a dedicated Web Engineer + SEO Specialist team, L1 Proactive Drafts autonomy, and daily check-ins."),
        ("Growth & Revenue Goal", "Create a growth project focused on inbound demos, content distribution, and outreach drafts under L1 autonomy with Sales Rep and Content Writer."),
        ("Client Initiative", "Create a project for a key client engagement with deliverables tracking, Account Manager as lead, L1 drafts only, and daily accountability."),
        ("Autonomous Build Sprint", "Create a technical build project set to L2 Autonomous Build where Web Engineer can work on branches and open PRs while pinging me on TaskBoard Brain mobile for decisions.")
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture {
                    if !isSending { onDismiss() }
                }

            VStack(spacing: 0) {
                modalHeader
                Rectangle().fill(V2Theme.border).frame(height: 1)

                HStack(spacing: 0) {
                    chatColumn
                        .frame(minWidth: 370, maxWidth: 430)

                    Rectangle().fill(V2Theme.border).frame(width: 1)

                    blueprintColumn
                        .frame(minWidth: 380, maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)

                Rectangle().fill(V2Theme.border).frame(height: 1)
                modalFooter
            }
            .frame(width: 890, height: 640)
            .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 28, y: 14)
        }
        .onAppear {
            composerFocused = true
        }
    }

    private var modalHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(V2Project.swatchColor(for: draft.color).opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: draft.icon.isEmpty ? "folder.badge.plus" : draft.icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Project.swatchColor(for: draft.color))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("Create Project & Goals")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("Describe the mission in chat or edit the blueprint directly. Syncs to TaskBoard, TaskBoard Brain, and TaskBoard Brain mobile.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.textSecondary)
            }

            Spacer()

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(V2Theme.surfaceRaised, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(V2Theme.surface)
    }

    private var chatColumn: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(turns) { turn in
                            HStack(alignment: .top) {
                                if turn.isUser { Spacer(minLength: 36) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(turn.isUser ? "You" : "Project Architect")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(turn.isUser ? V2Theme.focusBlue : V2Theme.textTertiary)
                                    V2RichMarkdownView(rawMarkdown: turn.text, compact: true)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    turn.isUser ? V2Theme.focusTintFill : V2Theme.surfaceSubtle,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(turn.isUser ? V2Theme.focusBlue.opacity(0.28) : V2Theme.border, lineWidth: 1)
                                )
                                if !turn.isUser { Spacer(minLength: 24) }
                            }
                            .id(turn.id)
                        }

                        if turns.count == 1 && !isSending {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Quick starters")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(V2Theme.textTertiary)
                                ForEach(starterPrompts, id: \.label) { item in
                                    Button {
                                        sendMessage(item.prompt)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(V2Theme.focusBlue)
                                            Text(item.label)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Spacer()
                                            Image(systemName: "arrow.up.right")
                                                .font(.system(size: 10))
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(V2Theme.border, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 4)
                        }

                        if isSending {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Drafting project blueprint...")
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                            .padding(.vertical, 6)
                            .id("loading-indicator")
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.revisionOrange)
                                .padding(9)
                                .background(V2Theme.revisionOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(14)
                }
                .onChange(of: turns.count) { _, _ in
                    if let last = turns.last {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Describe the project, goals, and autonomy...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .font(.system(size: 12.5))
                    .focused($composerFocused)
                    .onSubmit {
                        if !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending {
                            sendMessage(inputText)
                        }
                    }

                Button {
                    sendMessage(inputText)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(
                            (inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending)
                                ? V2Theme.textTertiary
                                : V2Theme.focusBlue,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending)
            }
            .padding(12)
            .background(V2Theme.surface)
        }
    }

    private var blueprintColumn: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                Text("LIVE PROJECT BLUEPRINT")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)

                // Name + Summary
                VStack(alignment: .leading, spacing: 8) {
                    labeledField("Project name") {
                        TextField("e.g. Promo Kit", text: $draft.name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))
                    }

                    labeledField("Mission & summary") {
                        TextField("What this project achieves and owns", text: $draft.summary, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(2...4)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }

                // Color & Icon pickers
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Color")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        HStack(spacing: 6) {
                            ForEach(V2Project.paletteKeys, id: \.key) { swatch in
                                Button {
                                    draft.color = swatch.key
                                } label: {
                                    Circle()
                                        .fill(V2Project.swatchColor(for: swatch.key))
                                        .frame(width: 18, height: 18)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(Color.white, lineWidth: draft.color == swatch.key ? 2 : 0)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(V2Theme.textPrimary, lineWidth: draft.color == swatch.key ? 1 : 0)
                                                .padding(-2)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(swatch.label)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Icon")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        HStack(spacing: 5) {
                            ForEach(V2Project.iconChoices.prefix(6), id: \.self) { iconName in
                                Button {
                                    draft.icon = iconName
                                } label: {
                                    Image(systemName: iconName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(draft.icon == iconName ? Color.white : V2Theme.textSecondary)
                                        .frame(width: 24, height: 24)
                                        .background(
                                            draft.icon == iconName ? V2Project.swatchColor(for: draft.color) : V2Theme.surface,
                                            in: RoundedRectangle(cornerRadius: 6)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(V2Theme.border, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Autonomy Level Picker
                VStack(alignment: .leading, spacing: 6) {
                    Text("Autonomy level")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)

                    HStack(spacing: 6) {
                        ForEach(V2ProjectAutonomyLevel.allCases) { level in
                            let selected = draft.autonomyLevel == level
                            Button {
                                draft.autonomyLevel = level
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Image(systemName: level.systemImage)
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text(level.rawValue)
                                            .font(.system(size: 11.5, weight: .bold))
                                    }
                                    Text(level.name)
                                        .font(.system(size: 10))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? Color.white : V2Theme.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 7)
                                .background(
                                    selected ? level.tintColor : V2Theme.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(selected ? level.tintColor : V2Theme.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(draft.autonomyLevel.description)
                        .font(.system(size: 11))
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Lead Agent + Check-in Cadence
                HStack(spacing: 10) {
                    labeledField("Accountability lead") {
                        Picker("", selection: $draft.leadAgent) {
                            ForEach(agentPickerOptions, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    labeledField("Check-in cadence") {
                        Picker("", selection: $draft.checkinCadence) {
                            ForEach(V2ProjectCadence.allCases) { cadence in
                                Text(cadence.label).tag(cadence)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                Toggle(isOn: $draft.pushToBrainAgentMobile) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Push accountability nudges to TaskBoard Brain mobile")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text("In-app Project chat plus mobile check-ins when goals slip or need decisions")
                            .font(.system(size: 10.5))
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                // Goals list
                VStack(alignment: .leading, spacing: 7) {
                    Text("Initial goals (\(draft.goals.count))")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)

                    ForEach(draft.goals) { goal in
                        HStack(spacing: 8) {
                            Image(systemName: "target")
                                .font(.system(size: 11))
                                .foregroundStyle(V2Project.swatchColor(for: draft.color))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(goal.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                if !goal.targetDate.isEmpty || !goal.ownerAgent.isEmpty {
                                    Text([goal.ownerAgent, goal.targetDate.isEmpty ? "" : "Due \(goal.targetDate)"]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " · "))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                            }
                            Spacer()
                            Button {
                                draft.goals.removeAll { $0.id == goal.id }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))
                    }

                    HStack(spacing: 6) {
                        TextField("Add a measurable goal...", text: $newGoalTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))
                            .onSubmit { addInlineGoal() }

                        Button("Add") { addInlineGoal() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.focusBlue)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(V2Theme.focusTintFill, in: RoundedRectangle(cornerRadius: 7))
                            .disabled(newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // Keywords + Repos
                HStack(spacing: 10) {
                    labeledField("Routing keywords (comma-separated)") {
                        TextField("offer, codes, promo", text: $keywordsText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))
                    }

                    labeledField("Linked repo / folder (optional)") {
                        TextField("~/dev/offer-and-codes", text: $reposText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }
            }
            .padding(16)
        }
        .background(V2Theme.columnBackground)
    }

    private var modalFooter: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.focusBlue)
                Text("Synced to ~/.taskboard/config/projects.json + Brain host + TaskBoard Brain mobile")
                    .font(.system(size: 11))
                    .foregroundStyle(V2Theme.textSecondary)
            }

            Spacer()

            V2GhostButton(title: "Cancel", compact: true) {
                onDismiss()
            }

            V2PrimaryButton(
                title: "Create Project",
                systemImage: "plus.circle.fill",
                disabled: !draft.isValidToCreate || isSending
            ) {
                finalizeCreation()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(V2Theme.surface)
    }

    private var agentPickerOptions: [String] {
        var list = availableAgents
        if !list.contains("Chief of Staff") {
            list.insert("Chief of Staff", at: 0)
        }
        if !draft.leadAgent.isEmpty && !list.contains(draft.leadAgent) {
            list.append(draft.leadAgent)
        }
        return list
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(V2Theme.textSecondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addInlineGoal() {
        let clean = newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        draft.goals.append(V2NewProjectGoalDraft(title: clean, ownerAgent: draft.leadAgent))
        newGoalTitle = ""
    }

    private func sendMessage(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return }
        inputText = ""
        errorMessage = nil
        turns.append(V2CreateProjectChatTurn(isUser: true, text: trimmed))
        isSending = true

        let history: [V2LocalChatMessage] = turns.dropLast().suffix(10).map { t in
            V2LocalChatMessage(
                id: t.id.uuidString,
                ts: V2ProjectsStore.nowISO(),
                role: t.isUser ? "alex" : "agent",
                text: t.text,
                modelLabel: nil
            )
        }
        var currentDraft = draft
        if !keywordsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentDraft.keywords = keywordsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if !reposText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            currentDraft.repos = reposText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let existingNames = projectsStore.projects.map(\.name)
        let agentsSnapshot = agentPickerOptions

        Task { @MainActor in
            do {
                let rawReply = try await V2GeminiChatService.shared.sendCreateProjectChat(
                    userMessage: trimmed,
                    history: history,
                    currentDraft: currentDraft.name.isEmpty ? nil : currentDraft,
                    existingProjectNames: existingNames,
                    availableAgents: agentsSnapshot
                )
                let parsed = V2CreateProjectBuilderService.extractDraft(from: rawReply)
                let replyProse = parsed.prose.isEmpty
                    ? "I updated the project blueprint on the right. Adjust anything you want, then click **Create Project**."
                    : parsed.prose
                turns.append(V2CreateProjectChatTurn(isUser: false, text: replyProse))
                if let nextDraft = parsed.draft {
                    draft = nextDraft
                    keywordsText = nextDraft.keywords.joined(separator: ", ")
                    reposText = nextDraft.repos.joined(separator: ", ")
                }
                isSending = false
            } catch {
                isSending = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func finalizeCreation() {
        var finalDraft = draft
        let extraKeywords = keywordsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !extraKeywords.isEmpty {
            finalDraft.keywords = extraKeywords
        }
        let extraRepos = reposText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !extraRepos.isEmpty {
            finalDraft.repos = extraRepos
        }
        let created = projectsStore.createProject(finalDraft)
        onCreated(created)
    }
}
#endif
