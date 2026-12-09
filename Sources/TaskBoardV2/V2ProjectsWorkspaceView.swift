#if os(macOS)
import AppKit
import Foundation
import Shared
import SwiftUI

enum V2ProjectsRightTab: String, Equatable, Hashable {
    case goals
    case work
    case autonomy
}

struct V2ProjectsWorkspaceView: View {
    let project: V2Project?
    let projectsStore: V2ProjectsStore
    let allAgents: [V2AgentEntry]
    let model: V2Model
    let priorities: [String: TodoPriority]
    @Binding var selectedGoalID: String?
    let sidebarVisible: Bool
    let onToggleSidebar: () -> Void
    let onCreateProject: () -> Void
    let onOpenFullTaskDetail: (TodoItem) -> Void
    let onFilterTasksByProject: (V2Project) -> Void
    let onOpenAgent: (String) -> Void

    @AppStorage(V2ChatModelOption.storageKey) private var selectedModelRaw = V2ChatModelOption.claudeOpus55.rawValue
    @AppStorage(V2ChatEffortOption.storageKey) private var selectedEffortRaw = V2ChatEffortOption.medium.rawValue
    @AppStorage("taskBoardV2ProjectsRightPaneVisible") private var showRightWorkspace = true

    @State private var rightTab: V2ProjectsRightTab = .goals
    @State private var copiedMessageID: String? = nil
    @State private var showAddGoalForm: Bool = false
    @State private var newGoalTitle: String = ""
    @State private var newGoalTargetDate: String = ""
    @State private var newGoalOwner: String = ""
    @State private var newGoalMetric: String = ""
    @State private var newGoalNextStep: String = ""
    @State private var checkinSummaryInput: String = ""
    @State private var checkinNeedsInput: String = ""
    @State private var toastMessage: String? = nil
    @State private var keywordsInput: String = ""
    @State private var reposInput: String = ""
    @State private var autonomyNotesInput: String = ""
    @State private var editedProjectID: String = ""
    @FocusState private var composerFocused: Bool

    private var chatStore: V2ProjectChatStore { V2ProjectChatStore.shared }

    private var selectedModel: V2ChatModelOption {
        get { V2ChatModelOption(storedRawValue: selectedModelRaw) }
        nonmutating set { selectedModelRaw = newValue.rawValue }
    }

    private var selectedEffort: V2ChatEffortOption {
        get {
            let stored = V2ChatEffortOption(rawValue: selectedEffortRaw) ?? .medium
            return selectedModel.clampedEffort(stored)
        }
        nonmutating set { selectedEffortRaw = newValue.rawValue }
    }

    private var agentNames: [String] {
        var names = allAgents.map(\.displayName)
        if !names.contains("Chief of Staff") {
            names.insert("Chief of Staff", at: 0)
        }
        return names
    }

    var body: some View {
        Group {
            if let project {
                projectSplitWorkspace(for: project)
                    .onAppear {
                        chatStore.loadIfNeeded(for: project.id)
                        syncEditableBuffers(for: project)
                    }
                    .onChange(of: project.id) { _, _ in
                        chatStore.loadIfNeeded(for: project.id)
                        syncEditableBuffers(for: project)
                    }
            } else {
                emptyProjectsState
            }
        }
        .overlay(alignment: .top) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(V2Theme.focusBlue, in: Capsule())
                    .shadow(color: Color.black.opacity(0.2), radius: 10, y: 4)
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(V2Theme.snappy, value: toastMessage)
    }

    private func syncEditableBuffers(for project: V2Project) {
        editedProjectID = project.id
        keywordsInput = project.keywords.joined(separator: ", ")
        reposInput = project.repos.joined(separator: ", ")
        autonomyNotesInput = project.autonomyNotes
        newGoalOwner = project.leadAgent
    }

    private func showToast(_ text: String) {
        toastMessage = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }

    // MARK: - Split Workspace (Middle Command Chat + Collapsible Right Goals/Work/Autonomy)

    private func projectSplitWorkspace(for project: V2Project) -> some View {
        let linkedTasks = projectsStore.matchingTasks(for: project, in: model.sortedItems, model: model)
        let activeSessions = Array(model.liveSessions.activeByPageID.values)
        let activeIDs = Set(activeSessions.map(\.sid))
        let recentSessions = model.liveSessions.recentByPageID.values.filter { !activeIDs.contains($0.sid) }
        let allSessions = activeSessions + recentSessions
        let matchingSessions = allSessions.filter { project.matches(session: $0) }
        let matchingReviews = model.liveSessions.reviewByPageID.values.filter { project.matches(review: $0) }
        let matchingExternal = projectsStore.externalSessions.filter { project.matches(activityNote: $0) }

        return GeometryReader { geo in
            let chatWidth = showRightWorkspace
                ? max(350, min(460, geo.size.width * 0.40))
                : geo.size.width

            HStack(spacing: 0) {
                middleCommandChatColumn(
                    project: project,
                    linkedTasks: linkedTasks,
                    liveSessions: matchingSessions
                )
                .frame(width: chatWidth)
                .frame(maxHeight: .infinity)

                if showRightWorkspace {
                    Rectangle()
                        .fill(V2Theme.border)
                        .frame(width: 1)

                    rightWorkspaceColumn(
                        project: project,
                        linkedTasks: linkedTasks,
                        liveSessions: matchingSessions,
                        reviews: matchingReviews,
                        externalSessions: matchingExternal
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(V2Theme.snappy, value: showRightWorkspace)
        }
    }

    // MARK: - Middle Column: Project Command Chat

    private func middleCommandChatColumn(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession]
    ) -> some View {
        let messages = chatStore.messages(for: project.id)
        let isBusy = chatStore.isSending(for: project.id)
        let errorText = chatStore.error(for: project.id)

        return VStack(spacing: 0) {
            // Top Header
            HStack(spacing: 8) {
                if !sidebarVisible {
                    V2TopBarIconButton(
                        systemImage: "sidebar.left",
                        size: 28,
                        iconSize: 13,
                        helpText: "Show sidebar"
                    ) {
                        onToggleSidebar()
                    }
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(project.accentColor.opacity(0.16))
                        .frame(width: 26, height: 26)
                    Image(systemName: project.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(project.accentColor)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                    Text("Lead: \(project.leadAgent) · \(project.checkinCadence.label) check-ins")
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // Quick Autonomy Tier Switcher Pill
                Menu {
                    ForEach(V2ProjectAutonomyLevel.allCases) { level in
                        Button {
                            projectsStore.setAutonomy(level, for: project.id)
                            showToast("\(project.name) set to \(level.rawValue) (\(level.name))")
                        } label: {
                            HStack {
                                Label("\(level.rawValue) - \(level.name)", systemImage: level.systemImage)
                                if project.autonomyLevel == level {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: project.autonomyLevel.systemImage)
                            .font(.system(size: 10, weight: .semibold))
                        Text(project.autonomyLevel.shortBadge)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(project.autonomyLevel.tintColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(project.autonomyLevel.tintColor.opacity(0.13), in: Capsule())
                    .overlay(Capsule().strokeBorder(project.autonomyLevel.tintColor.opacity(0.32), lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Switch autonomy level for \(project.name)")

                if !messages.isEmpty {
                    V2TopBarIconButton(
                        systemImage: "arrow.counterclockwise",
                        size: 26,
                        iconSize: 11,
                        helpText: "Clear project chat history"
                    ) {
                        chatStore.clearThread(for: project.id)
                    }
                }

                if !showRightWorkspace {
                    V2TopBarIconButton(
                        systemImage: "sidebar.right",
                        size: 28,
                        iconSize: 13,
                        helpText: "Show Goals, Work & Autonomy panel"
                    ) {
                        withAnimation(V2Theme.snappy) {
                            showRightWorkspace = true
                        }
                    }
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 8)
            .padding(.horizontal, 14)
            .frame(height: V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Conversation Feed
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty {
                            projectChatWelcomeCard(
                                project: project,
                                linkedTasks: linkedTasks,
                                liveSessions: liveSessions
                            )
                        } else {
                            ForEach(messages) { msg in
                                chatBubble(msg, project: project)
                                    .id(msg.id)
                            }
                        }

                        if isBusy {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("\(project.leadAgent) is reviewing \(project.name) with \(selectedModel.shortLabel)...")
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10))
                            .id("busy-indicator")
                        }

                        if let errorText {
                            Text(errorText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.revisionOrange)
                                .padding(10)
                                .background(V2Theme.revisionOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(14)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(V2Theme.windowBackground)

            // Bottom Composer Card (matching Agents view)
            projectComposerCard(
                project: project,
                linkedTasks: linkedTasks,
                liveSessions: liveSessions,
                isBusy: isBusy
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 6)
            .background(V2Theme.windowBackground)
        }
    }

    private func projectChatWelcomeCard(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(project.accentColor.opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: project.icon)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(project.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(project.name) Command")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("\(project.leadAgent) · \(project.autonomyLevel.rawValue) \(project.autonomyLevel.name)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(project.autonomyLevel.tintColor)
                }
            }

            if !project.summary.isEmpty {
                Text(project.summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(V2Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                miniStatChip(icon: "target", text: "\(project.goals.count) goals · \(project.averageProgress)%")
                miniStatChip(icon: "checklist", text: "\(linkedTasks.count) open tasks")
                if !liveSessions.isEmpty {
                    miniStatChip(icon: "bolt.fill", text: "\(liveSessions.count) live", tint: Color(red: 0.14, green: 0.65, blue: 0.42))
                }
            }

            Divider()

            Text("Quick command actions")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V2Theme.textTertiary)

            VStack(spacing: 7) {
                quickActionRow(
                    icon: "bell.badge.fill",
                    title: "Run accountability check-in",
                    subtitle: "Review goals, flag what is slipping, and push nudge to mobile"
                ) {
                    chatStore.send(
                        to: project,
                        message: "Run a sharp accountability check-in for \(project.name): summarize goal progress in a table, call out anything slipping or blocked, list what agents have prepared, and give me the exact 1-2 decisions you need from me today.",
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        boardModel: model,
                        chatModel: selectedModel,
                        effort: selectedEffort,
                        recordCheckinAfter: true,
                        projectsStore: projectsStore
                    )
                }

                quickActionRow(
                    icon: "list.bullet.indent",
                    title: "Break goals into next tasks",
                    subtitle: "Propose concrete delegated tasks for the project team"
                ) {
                    chatStore.send(
                        to: project,
                        message: "Look at our active goals and open tasks for \(project.name), and give me a clean table of the next concrete tasks we should delegate across \(project.teamAgents.joined(separator: ", ")) under our \(project.autonomyLevel.rawValue) autonomy level.",
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        boardModel: model,
                        chatModel: selectedModel,
                        effort: selectedEffort
                    )
                }

                quickActionRow(
                    icon: "hand.raised.fill",
                    title: "What needs my decision first?",
                    subtitle: "Rank urgent approvals and blockers waiting on Alex"
                ) {
                    chatStore.send(
                        to: project,
                        message: "What is blocked on me right now in \(project.name)? Rank the top decisions I should make in the next 15 minutes to unblock the team.",
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        boardModel: model,
                        chatModel: selectedModel,
                        effort: selectedEffort
                    )
                }
            }
        }
        .padding(14)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func miniStatChip(icon: String, text: String, tint: Color = V2Theme.textSecondary) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(V2Theme.surfaceSubtle, in: Capsule())
        .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func quickActionRow(
        icon: String,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                    .frame(width: 24, height: 24)
                    .background(V2Theme.focusTintFill, in: RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(V2Theme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chatBubble(_ msg: V2ProjectDirectMessage, project: V2Project) -> some View {
        VStack(alignment: msg.isUser ? .trailing : .leading, spacing: 4) {
            if msg.isUser {
                HStack {
                    Spacer(minLength: 40)
                    Text(msg.text)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(msg.responderName ?? project.leadAgent)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(project.accentColor)
                        if let modelLabel = msg.modelLabel {
                            Text("· \(modelLabel)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        if let effortLabel = msg.effortLabel {
                            Text("(\(effortLabel))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        if let sec = msg.workedSeconds {
                            Text("· \(sec)s")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(msg.text, forType: .string)
                            copiedMessageID = msg.id
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                                if copiedMessageID == msg.id { copiedMessageID = nil }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: copiedMessageID == msg.id ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 9.5))
                                Text(copiedMessageID == msg.id ? "Copied" : "Copy")
                                    .font(.system(size: 10.5))
                            }
                            .foregroundStyle(V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }

                    V2RichMarkdownView(
                        rawMarkdown: msg.text,
                        agentName: msg.responderName ?? project.leadAgent,
                        compact: true
                    )
                }
                .padding(12)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(V2Theme.border, lineWidth: 1)
                )
            }
        }
    }

    private func projectComposerCard(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession],
        isBusy: Bool
    ) -> some View {
        let draftBinding = chatStore.draftBinding(for: project.id)
        let trimmed = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSend = !trimmed.isEmpty && !isBusy

        return VStack(alignment: .leading, spacing: 8) {
            TextField("Message \(project.leadAgent) about \(project.name)...", text: draftBinding, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...5)
                .focused($composerFocused)
                .onSubmit {
                    if canSend {
                        chatStore.send(
                            to: project,
                            message: trimmed,
                            linkedTasks: linkedTasks,
                            liveSessions: liveSessions,
                            boardModel: model,
                            chatModel: selectedModel,
                            effort: selectedEffort
                        )
                    }
                }

            HStack(spacing: 8) {
                V2ModelCascadingPickerButton(selection: Binding(
                    get: { selectedModel },
                    set: { next in
                        selectedModelRaw = next.rawValue
                        selectedEffortRaw = next.clampedEffort(selectedEffort).rawValue
                    }
                ))

                Menu {
                    ForEach(selectedModel.supportedEfforts) { opt in
                        Button {
                            selectedEffortRaw = opt.rawValue
                        } label: {
                            HStack {
                                Text(opt.label)
                                if selectedEffort == opt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(selectedEffort.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(V2Theme.surfaceSubtle.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .strokeBorder(V2Theme.border.opacity(0.8), lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Reasoning effort for \(selectedModel.shortLabel)")

                Spacer(minLength: 4)

                Button {
                    guard canSend else { return }
                    chatStore.send(
                        to: project,
                        message: trimmed,
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        boardModel: model,
                        chatModel: selectedModel,
                        effort: selectedEffort
                    )
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(canSend ? V2Theme.focusBlue : V2Theme.textTertiary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(composerFocused ? V2Theme.focusBlue.opacity(0.55) : V2Theme.borderStrong, lineWidth: 1)
        )
    }

    // MARK: - Right Workspace Column (Goals | Work & Sessions | Autonomy & Team)

    private func rightWorkspaceColumn(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession],
        reviews: [V2AgentReviewItem],
        externalSessions: [V2ExternalActivitySession]
    ) -> some View {
        VStack(spacing: 0) {
            // Top Tab Bar
            HStack(spacing: 6) {
                tabPill(title: "Goals (\(project.goals.count))", icon: "target", selected: rightTab == .goals) {
                    rightTab = .goals
                }
                tabPill(
                    title: "Work & Sessions (\(linkedTasks.count + liveSessions.count))",
                    icon: "list.bullet.rectangle",
                    selected: rightTab == .work
                ) {
                    rightTab = .work
                }
                tabPill(title: "Autonomy & Team", icon: "slider.horizontal.3", selected: rightTab == .autonomy) {
                    rightTab = .autonomy
                }

                Spacer(minLength: 4)

                V2TopBarIconButton(
                    systemImage: "sidebar.right",
                    size: 28,
                    iconSize: 13,
                    active: true,
                    helpText: "Collapse right panel (chat only)"
                ) {
                    withAnimation(V2Theme.snappy) {
                        showRightWorkspace = false
                    }
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 8)
            .padding(.horizontal, 16)
            .frame(height: V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            Group {
                switch rightTab {
                case .goals:
                    goalsTabContent(project: project, linkedTasks: linkedTasks, liveSessions: liveSessions)
                case .work:
                    workAndSessionsTabContent(
                        project: project,
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        reviews: reviews,
                        externalSessions: externalSessions
                    )
                case .autonomy:
                    autonomyAndTeamTabContent(project: project)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(V2Theme.columnBackground)
        }
    }

    private func tabPill(title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? V2Theme.textPrimary : V2Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(selected ? V2Theme.surfaceSubtle : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? V2Theme.border : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Goals & Accountability

    private func goalsTabContent(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession]
    ) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                // KPI Summary Strip
                HStack(spacing: 10) {
                    kpiCard(
                        title: "Avg Progress",
                        value: "\(project.averageProgress)%",
                        subtitle: "\(project.goals.count) active goal\(project.goals.count == 1 ? "" : "s")",
                        tint: project.accentColor
                    )
                    kpiCard(
                        title: "Autonomy Tier",
                        value: project.autonomyLevel.rawValue,
                        subtitle: project.autonomyLevel.name,
                        tint: project.autonomyLevel.tintColor
                    )
                    kpiCard(
                        title: "Open Work",
                        value: "\(linkedTasks.count)",
                        subtitle: liveSessions.isEmpty ? "No live runs" : "\(liveSessions.count) active run\(liveSessions.count == 1 ? "" : "s")",
                        tint: V2Theme.focusBlue
                    )
                    kpiCard(
                        title: "Attention",
                        value: "\(project.atRiskCount)",
                        subtitle: project.atRiskCount == 0 ? "All goals steady" : "At risk / blocked",
                        tint: project.atRiskCount > 0 ? V2Theme.revisionOrange : Color(red: 0.14, green: 0.65, blue: 0.42)
                    )
                }

                // Section Header + Add Goal button
                HStack {
                    Text("OBJECTIVES & GOALS")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)
                    Spacer()
                    Button {
                        withAnimation(V2Theme.snappy) {
                            showAddGoalForm.toggle()
                            if newGoalOwner.isEmpty { newGoalOwner = project.leadAgent }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: showAddGoalForm ? "xmark" : "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(showAddGoalForm ? "Cancel" : "Add Goal")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(V2Theme.focusBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(V2Theme.focusTintFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if showAddGoalForm {
                    addGoalCard(project: project)
                }

                if project.goals.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "target")
                            .font(.system(size: 24))
                            .foregroundStyle(V2Theme.textTertiary)
                        Text("No goals yet for \(project.name)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text("Add a measurable goal so your agents know what to drive and hold you accountable to.")
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                } else {
                    VStack(spacing: 10) {
                        ForEach(project.goals) { goal in
                            goalCard(goal: goal, project: project, linkedTasks: linkedTasks, liveSessions: liveSessions)
                        }
                    }
                }

                // Accountability Check-ins Log + Log Check-in form
                accountabilitySection(project: project)
            }
            .padding(18)
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(V2Theme.textTertiary)
            Text(value)
                .font(.system(size: 20, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(V2Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func addGoalCard(project: V2Project) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("New Goal")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)

            TextField("Goal title (e.g. Ship Promo Kit checkout by Dec 15)", text: $newGoalTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))

            HStack(spacing: 8) {
                TextField("Target date (YYYY-MM-DD)", text: $newGoalTargetDate)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))

                Picker("Owner", selection: $newGoalOwner) {
                    ForEach(agentNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            HStack(spacing: 8) {
                TextField("Success metric (optional)", text: $newGoalMetric)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))

                TextField("Immediate next step (optional)", text: $newGoalNextStep)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))
            }

            HStack {
                Spacer()
                V2PrimaryButton(
                    title: "Save Goal",
                    systemImage: "checkmark",
                    disabled: newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    projectsStore.addGoal(
                        to: project.id,
                        title: newGoalTitle,
                        targetDate: newGoalTargetDate,
                        ownerAgent: newGoalOwner.isEmpty ? project.leadAgent : newGoalOwner,
                        metric: newGoalMetric,
                        nextStep: newGoalNextStep
                    )
                    newGoalTitle = ""
                    newGoalTargetDate = ""
                    newGoalMetric = ""
                    newGoalNextStep = ""
                    withAnimation(V2Theme.snappy) { showAddGoalForm = false }
                    showToast("Goal added & synced to TaskBoard Brain")
                }
            }
        }
        .padding(14)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.focusBlue.opacity(0.45), lineWidth: 1))
    }

    private func goalCard(
        goal: V2ProjectGoal,
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession]
    ) -> some View {
        let isHighlighted = (selectedGoalID == goal.id)
        let effAutonomy = project.effectiveAutonomy(for: goal)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                // Status picker pill
                Menu {
                    ForEach(V2ProjectGoalStatus.allCases) { st in
                        Button {
                            projectsStore.updateGoal(in: project.id, goalID: goal.id) { g in
                                g.status = st
                                if st == .achieved { g.progress = 100 }
                            }
                        } label: {
                            Label(st.label, systemImage: st.systemImage)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: goal.status.systemImage)
                            .font(.system(size: 10.5))
                        Text(goal.status.label)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(goal.status.tintColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(goal.status.tintColor.opacity(0.13), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                // Goal-level Autonomy Override Picker
                Menu {
                    Button {
                        projectsStore.updateGoal(in: project.id, goalID: goal.id) { $0.autonomyOverride = nil }
                    } label: {
                        Text("Inherit project (\(project.autonomyLevel.rawValue) \(project.autonomyLevel.name))")
                    }
                    Divider()
                    ForEach(V2ProjectAutonomyLevel.allCases) { lvl in
                        Button {
                            projectsStore.updateGoal(in: project.id, goalID: goal.id) { $0.autonomyOverride = lvl }
                        } label: {
                            Label("Override: \(lvl.rawValue) - \(lvl.name)", systemImage: lvl.systemImage)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: effAutonomy.systemImage)
                            .font(.system(size: 9.5))
                        Text(goal.autonomyOverride != nil ? "\(effAutonomy.rawValue) override" : effAutonomy.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(effAutonomy.tintColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(effAutonomy.tintColor.opacity(0.1), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: 4)

                if !goal.targetDate.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 10))
                        Text(goal.targetDate)
                            .font(.system(size: 11).monospacedDigit())
                    }
                    .foregroundStyle(V2Theme.textTertiary)
                }

                // Owner Agent picker
                Menu {
                    ForEach(agentNames, id: \.self) { name in
                        Button(name) {
                            projectsStore.updateGoal(in: project.id, goalID: goal.id) { $0.ownerAgent = name }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 10.5))
                        Text(goal.ownerAgent)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(V2Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    projectsStore.deleteGoal(in: project.id, goalID: goal.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Delete goal")
            }

            Text(goal.title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            // Progress bar + interactive quick percentage steppers
            HStack(spacing: 10) {
                GeometryReader { barGeo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(V2Theme.surfaceRaised)
                            .frame(height: 7)
                        Capsule()
                            .fill(goal.status == .achieved ? V2Theme.focusBlue : project.accentColor)
                            .frame(width: max(6, barGeo.size.width * CGFloat(goal.progress) / 100.0), height: 7)
                    }
                }
                .frame(height: 7)

                Text("\(goal.progress)%")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textPrimary)
                    .frame(width: 36, alignment: .trailing)

                HStack(spacing: 3) {
                    Button {
                        projectsStore.updateGoal(in: project.id, goalID: goal.id) { g in
                            g.progress = max(0, g.progress - 10)
                            if g.progress < 100 && g.status == .achieved { g.status = .onTrack }
                        }
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 20, height: 20)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)

                    Button {
                        projectsStore.updateGoal(in: project.id, goalID: goal.id) { g in
                            g.progress = min(100, g.progress + 10)
                            if g.progress == 100 { g.status = .achieved }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 20, height: 20)
                            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }

            if !goal.metric.isEmpty || !goal.nextStep.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !goal.metric.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text("Metric:")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(goal.metric)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                    }
                    if !goal.nextStep.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text("Next:")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(goal.nextStep)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.textPrimary)
                        }
                    }
                }
                .padding(.top, 2)
            }

            HStack {
                Spacer()
                Button {
                    chatStore.send(
                        to: project,
                        message: "Focus on this goal: \"\(goal.title)\" (currently \(goal.progress)%, status: \(goal.status.label), autonomy: \(effAutonomy.rawValue)). Tell me what is blocking faster progress and propose the next 3 concrete moves.",
                        linkedTasks: linkedTasks,
                        liveSessions: liveSessions,
                        boardModel: model,
                        chatModel: selectedModel,
                        effort: selectedEffort
                    )
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 10.5))
                        Text("Drive this goal in chat")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(V2Theme.focusBlue)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isHighlighted ? project.accentColor : V2Theme.border, lineWidth: isHighlighted ? 1.5 : 1)
        )
        .onTapGesture {
            selectedGoalID = (selectedGoalID == goal.id) ? nil : goal.id
        }
    }

    private func accountabilitySection(project: V2Project) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ACCOUNTABILITY CHECK-INS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: project.pushesToBrainAgentMobile ? "iphone.radiowaves.left.and.right" : "macwindow")
                        .font(.system(size: 10.5))
                    Text(project.pushesToBrainAgentMobile ? "TaskBoard + TaskBoard Brain mobile" : "TaskBoard only")
                        .font(.system(size: 11))
                }
                .foregroundStyle(V2Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                TextField("Log a check-in or accountability note...", text: $checkinSummaryInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))

                HStack(spacing: 8) {
                    TextField("Needs Alex / blocker (optional)", text: $checkinNeedsInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(V2Theme.border, lineWidth: 1))

                    V2PrimaryButton(
                        title: project.pushesToBrainAgentMobile ? "Log & Nudge Mobile" : "Log Check-in",
                        systemImage: "bell.badge",
                        disabled: checkinSummaryInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        projectsStore.logCheckin(
                            for: project.id,
                            summary: checkinSummaryInput,
                            needsUser: checkinNeedsInput,
                            agent: project.leadAgent,
                            pushMobile: project.pushesToBrainAgentMobile
                        )
                        checkinSummaryInput = ""
                        checkinNeedsInput = ""
                        showToast(project.pushesToBrainAgentMobile ? "Check-in logged & pushed to TaskBoard Brain mobile" : "Check-in logged")
                    }
                }
            }
            .padding(12)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            if !project.checkins.isEmpty {
                VStack(spacing: 8) {
                    ForEach(project.checkins.suffix(6).reversed()) { chk in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(chk.agent)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(project.accentColor)
                                Text("· \(String(chk.ts.prefix(16)).replacingOccurrences(of: "T", with: " "))")
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                                Spacer()
                            }
                            Text(chk.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(V2Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !chk.needsUser.isEmpty {
                                HStack(alignment: .top, spacing: 5) {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(V2Theme.revisionOrange)
                                        .padding(.top, 2)
                                    Text("Needs Alex: \(chk.needsUser)")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(V2Theme.revisionOrange)
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(11)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Work & Active Sessions Radar

    private func workAndSessionsTabContent(
        project: V2Project,
        linkedTasks: [TodoItem],
        liveSessions: [V2LiveAgentSession],
        reviews: [V2AgentReviewItem],
        externalSessions: [V2ExternalActivitySession]
    ) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                // Live Sessions & Antigravity Radar
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("ACTIVE AGENT & ANTIGRAVITY SESSIONS")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                        Spacer()
                        Button {
                            projectsStore.reloadExternalSessions()
                            model.syncNow()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5))
                                Text("Refresh")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(V2Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if liveSessions.isEmpty && reviews.isEmpty && externalSessions.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 15))
                                .foregroundStyle(V2Theme.textTertiary)
                            Text("No active sessions matched to \(project.name) yet. Add keywords or a repo path under Autonomy & Team to auto-link Antigravity, Codex, Claude, and TaskBoard Brain runs.")
                                .font(.system(size: 12))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                    } else {
                        VStack(spacing: 8) {
                            ForEach(liveSessions) { sess in
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(sess.isActive ? Color(red: 0.14, green: 0.65, blue: 0.42) : V2Theme.textTertiary)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(sess.friendlyAgent)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Text(sess.engineDisplay.isEmpty ? sess.engine : sess.engineDisplay)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(V2Theme.focusBlue)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(V2Theme.focusTintFill, in: Capsule())
                                        }
                                        Text(sess.title)
                                            .font(.system(size: 12))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Text(sess.displayActivity)
                                            .font(.system(size: 11))
                                            .foregroundStyle(V2Theme.textSecondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                            }

                            ForEach(reviews) { rev in
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(V2Theme.focusBlue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(rev.friendlyAgent) · Ready for review")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(V2Theme.focusBlue)
                                        Text(rev.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        if let first = rev.summaryPoints.first {
                                            Text(first)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(V2Theme.textSecondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                            }

                            ForEach(externalSessions.prefix(6)) { ext in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Image(systemName: ext.isAntigravity ? "sparkles" : "terminal")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(ext.isAntigravity ? Color(red: 0.56, green: 0.34, blue: 0.92) : V2Theme.textSecondary)
                                        Text(ext.sourceLabel)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Text("· \(ext.agent)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(V2Theme.textSecondary)
                                        Spacer()
                                        Text(String(ext.ts.prefix(16)).replacingOccurrences(of: "T", with: " "))
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundStyle(V2Theme.textTertiary)
                                    }
                                    Text(ext.summary)
                                        .font(.system(size: 12))
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .lineLimit(3)
                                    if !ext.waiting.isEmpty {
                                        Text("Waiting: \(ext.waiting)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(V2Theme.revisionOrange)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(12)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                        }
                    }
                }

                // Linked TaskBoard Tasks
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("LINKED TASKBOARD TASKS (\(linkedTasks.count))")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                        Spacer()
                        Button {
                            onFilterTasksByProject(project)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 10.5))
                                Text("Open in Tasks view")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(V2Theme.focusBlue)
                        }
                        .buttonStyle(.plain)
                    }

                    if linkedTasks.isEmpty {
                        Text("No open TaskBoard tasks currently match \(project.name)'s keywords or clients.")
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.textSecondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                    } else {
                        VStack(spacing: 6) {
                            ForEach(linkedTasks) { task in
                                let st = model.effectiveStatus(for: task)
                                Button {
                                    onOpenFullTaskDetail(task)
                                } label: {
                                    HStack(spacing: 10) {
                                        V2StatusDot(color: V2Theme.statusColor(st), size: 7.5)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(V2PlainText.humanize(task.title))
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineLimit(1)
                                            HStack(spacing: 6) {
                                                Text(V2Theme.statusShortLabel(st))
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(V2Theme.statusColor(st))
                                                if let client = task.client, !client.isEmpty {
                                                    Text("· \(client)")
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(V2Theme.textTertiary)
                                                }
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(V2Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    // MARK: - Tab 3: Autonomy Matrix & Team Configuration

    private func autonomyAndTeamTabContent(project: V2Project) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                // 4-Tier Autonomy Selector
                VStack(alignment: .leading, spacing: 10) {
                    Text("AUTONOMY LEVEL FOR \(project.name.uppercased())")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(V2ProjectAutonomyLevel.allCases) { level in
                            let selected = project.autonomyLevel == level
                            Button {
                                projectsStore.setAutonomy(level, for: project.id)
                                autonomyNotesInput = level.description
                                showToast("\(project.name) autonomy updated to \(level.rawValue) & synced")
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 6) {
                                        Image(systemName: level.systemImage)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(selected ? Color.white : level.tintColor)
                                            .frame(width: 24, height: 24)
                                            .background(selected ? level.tintColor : level.tintColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))

                                        VStack(alignment: .leading, spacing: 0) {
                                            Text("\(level.rawValue) · \(level.name)")
                                                .font(.system(size: 12.5, weight: .bold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                        }
                                        Spacer()
                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 14))
                                                .foregroundStyle(level.tintColor)
                                        }
                                    }

                                    Text(level.description)
                                        .font(.system(size: 11))
                                        .foregroundStyle(V2Theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(level.capabilities, id: \.self) { cap in
                                            HStack(alignment: .top, spacing: 5) {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(level.tintColor)
                                                    .padding(.top, 2)
                                                Text(cap)
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(V2Theme.textPrimary)
                                            }
                                        }
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    selected ? level.tintColor.opacity(0.08) : V2Theme.surface,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(selected ? level.tintColor : V2Theme.border, lineWidth: selected ? 1.5 : 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Custom Autonomy Guardrails field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom autonomy rules & boundaries")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        HStack(spacing: 8) {
                            TextField("Guardrails for agents on this project...", text: $autonomyNotesInput, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .lineLimit(2...4)
                                .padding(9)
                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))

                            V2GhostButton(title: "Save", compact: true) {
                                projectsStore.updateProject(project.id) { $0.autonomyNotes = autonomyNotesInput }
                                showToast("Autonomy rules saved")
                            }
                        }
                    }
                }

                // Accountability Lead, Cadence & TaskBoard Brain Mobile Nudges
                VStack(alignment: .leading, spacing: 10) {
                    Text("ACCOUNTABILITY & MOBILE NUDGES")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Accountability Lead")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(V2Theme.textSecondary)
                                Picker("", selection: Binding(
                                    get: { project.leadAgent },
                                    set: { next in
                                        projectsStore.updateProject(project.id) { proj in
                                            proj.leadAgent = next
                                            if !proj.teamAgents.contains(where: { $0.caseInsensitiveCompare(next) == .orderedSame }) {
                                                proj.teamAgents.insert(next, at: 0)
                                            }
                                        }
                                    }
                                )) {
                                    ForEach(agentNames, id: \.self) { name in
                                        Text(name).tag(name)
                                    }
                                }
                                .labelsHidden()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Check-in Cadence")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(V2Theme.textSecondary)
                                Picker("", selection: Binding(
                                    get: { project.checkinCadence },
                                    set: { next in
                                        projectsStore.updateProject(project.id) { $0.checkinCadence = next }
                                    }
                                )) {
                                    ForEach(V2ProjectCadence.allCases) { cadence in
                                        Text(cadence.label).tag(cadence)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { project.pushesToBrainAgentMobile },
                            set: { enabled in
                                projectsStore.updateProject(project.id) { proj in
                                    proj.nudgeChannels = enabled ? ["taskboard", "brainagent_mobile"] : ["taskboard"]
                                }
                                showToast(enabled ? "Mobile TaskBoard Brain nudges enabled" : "Set to TaskBoard only")
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Push accountability nudges to TaskBoard Brain mobile")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                Text("Sends check-ins and decision prompts to both TaskBoard and your TaskBoard Brain mobile app")
                                    .font(.system(size: 11))
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(14)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }

                // Assigned Agents Team Roster
                VStack(alignment: .leading, spacing: 10) {
                    Text("ASSIGNED AGENTS TEAM")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 8)], spacing: 8) {
                        ForEach(agentNames, id: \.self) { agentName in
                            let isLead = project.leadAgent.caseInsensitiveCompare(agentName) == .orderedSame
                            let isMember = isLead || project.teamAgents.contains { $0.caseInsensitiveCompare(agentName) == .orderedSame }

                            HStack(spacing: 6) {
                                Button {
                                    guard !isLead else { return }
                                    projectsStore.updateProject(project.id) { proj in
                                        if let idx = proj.teamAgents.firstIndex(where: { $0.caseInsensitiveCompare(agentName) == .orderedSame }) {
                                            proj.teamAgents.remove(at: idx)
                                        } else {
                                            proj.teamAgents.append(agentName)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: isMember ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 12))
                                            .foregroundStyle(isLead ? project.accentColor : (isMember ? V2Theme.focusBlue : V2Theme.textTertiary))
                                        Text(agentName)
                                            .font(.system(size: 12, weight: isMember ? .semibold : .regular))
                                            .foregroundStyle(isMember ? V2Theme.textPrimary : V2Theme.textSecondary)
                                            .lineLimit(1)
                                        if isLead {
                                            Text("Lead")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(project.accentColor)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(project.accentColor.opacity(0.14), in: Capsule())
                                        }
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer(minLength: 2)

                                Button {
                                    onOpenAgent(agentName)
                                } label: {
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 10))
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                                .buttonStyle(.plain)
                                .help("Open \(agentName) in Agents")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(isMember ? V2Theme.surface : V2Theme.surfaceSubtle.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isMember ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1)
                            )
                        }
                    }
                }

                // Routing Keywords & Linked Repos
                VStack(alignment: .leading, spacing: 10) {
                    Text("TASK & ANTIGRAVITY SESSION LINKING")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)

                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Matching keywords (comma-separated)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                            TextField("offer, codes, promo", text: $keywordsInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Linked local repos / project folders (comma-separated)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                            TextField("~/dev/offer-and-codes, ~/mac-menubar-widget", text: $reposInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(V2Theme.border, lineWidth: 1))
                        }

                        HStack {
                            Button(role: .destructive) {
                                projectsStore.archiveProject(project.id)
                                showToast("Archived \(project.name)")
                            } label: {
                                Label("Archive Project", systemImage: "archivebox")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            V2PrimaryButton(title: "Save Links & Sync", systemImage: "checkmark") {
                                let kws = keywordsInput.split(separator: ",")
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                let rps = reposInput.split(separator: ",")
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                projectsStore.updateProject(project.id) { proj in
                                    proj.keywords = kws
                                    proj.sessionHints = kws
                                    proj.repos = rps
                                }
                                showToast("Links saved & synced to Brain host")
                            }
                        }
                    }
                    .padding(14)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }
            .padding(18)
        }
    }

    private var emptyProjectsState: some View {
        VStack(spacing: 14) {
            Image(systemName: "target")
                .font(.system(size: 34))
                .foregroundStyle(V2Theme.focusBlue)
            Text("Start Your Projects & Goals OS")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
            Text("Organize Acme Analytics, Client Work, Metrics Hub, and Promo Kit with per-project autonomy levels and agent accountability.")
                .font(.system(size: 13))
                .foregroundStyle(V2Theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            V2PrimaryButton(title: "Create Project", systemImage: "plus.circle.fill") {
                onCreateProject()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(V2Theme.windowBackground)
    }
}
#endif
