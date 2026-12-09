#if os(macOS)
import AppKit
import Shared
import SwiftUI

struct V2Sidebar: View {
    let model: V2Model
    @Binding var workspace: V2WorkspaceSection
    @Binding var viewSelection: V2ViewSelection
    @Binding var facets: V2Facets
    @Binding var agentFacets: V2AgentFacets
    @Binding var query: String
    let statusCounts: [TodoStatus: Int]
    let totalCount: Int
    let revisionRequestedCount: Int
    let archivedCount: Int
    let clients: [String]
    let availableOrigins: [TaskOrigin]
    let totalAgentsCount: Int
    let filteredAgentsCount: Int
    let agentPlatformCounts: [(platform: String, count: Int)]
    let availableAgentRoles: [V2AgentRoleCategory]
    let availableAgentPurposes: [V2AgentPurposeCategory]
    let agentEntries: [V2AgentEntry]
    let agentTasksByID: [String: [TodoItem]]
    @Binding var selectedAgentID: String?
    @Binding var selectedAgentTaskID: String?
    @Binding var expandedAgentIDs: Set<String>
    let onEditAgentProfile: (V2AgentEntry) -> Void
    var onCreateAgent: (() -> Void)? = nil
    var projects: [V2Project] = []
    var projectTaskCounts: [String: Int] = [:]
    var liveProjectIDs: Set<String> = []
    var projectsAtRiskCount: Int = 0
    @Binding var selectedProjectID: String?
    @Binding var selectedProjectGoalID: String?
    @Binding var expandedProjectIDs: Set<String>
    var onCreateProject: (() -> Void)? = nil
    @Binding var learningTab: V2LearningFilterTab
    @Binding var learningCategory: String?
    let learningPendingCount: Int
    let learningAnsweredCount: Int
    let learningTotalCount: Int
    let learningRulesCount: Int
    let learningCategories: [String]
    let onDropToStatus: ([String], TodoStatus) -> Bool
    let onToggleSidebar: () -> Void
    let onOpenConnections: () -> Void

    @FocusState private var searchFocused: Bool
    @AppStorage(V2SidebarLayoutMode.storageKey) private var sidebarLayoutRaw = V2SidebarLayoutMode.rail.rawValue

    private var sidebarLayout: V2SidebarLayoutMode {
        V2SidebarLayoutMode(rawValue: sidebarLayoutRaw) ?? .rail
    }

    private var hasActiveFilters: Bool {
        switch workspace {
        case .projects:
            return !query.isEmpty
        case .tasks:
            return !facets.isEmpty || viewSelection != .all || !query.isEmpty
        case .agents:
            return !query.isEmpty
        case .learning:
            return learningCategory != nil || !query.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Full-width top brand band aligned to exact V2Theme.topBarHeight (64pt)
            brandHeader
                .frame(height: V2Theme.topBarHeight)

            Rectangle()
                .fill(V2Theme.border)
                .frame(height: 1)

            if sidebarLayout == .rail {
                railBody
            } else {
                classicBody
            }

            Rectangle()
                .fill(V2Theme.border)
                .frame(height: 1)

            // Full-width bottom band: Settings + Sync now
            bottomFooter
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: sidebarLayout == .rail ? 268 : 246)
        .background(V2Theme.sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(V2Theme.border)
                .frame(width: 1)
        }
    }

    // MARK: - Top Brand Band (Traffic-light safe, aligned with main top bar)

    private var brandHeader: some View {
        HStack(spacing: 9) {
            V2TaskBoardLogo(size: 20)
            Text("TaskBoard")
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(V2Theme.textPrimary)
            Spacer(minLength: 4)
            V2TopBarIconButton(
                systemImage: "sidebar.left",
                size: 28,
                iconSize: 13,
                helpText: "Hide sidebar"
            ) {
                onToggleSidebar()
            }
            .accessibilityLabel("Hide sidebar")
        }
        .padding(.top, 28)
        .padding(.bottom, 8)
        .padding(.leading, 14)
        .padding(.trailing, 10)
    }

    // MARK: - Midnight Icon Rail Body (Left 50pt Workspace Rail + Right Views Panel)

    private var railBody: some View {
        HStack(spacing: 0) {
            // Narrow left workspace icon rail
            VStack(spacing: 6) {
                V2RailWorkspaceButton(
                    systemImage: "target",
                    label: "Projects",
                    count: projects.count,
                    isSelected: workspace == .projects,
                    showPendingDot: projectsAtRiskCount > 0 && workspace != .projects
                ) {
                    selectWorkspace(.projects)
                }

                V2RailWorkspaceButton(
                    systemImage: "square.grid.2x2",
                    label: "All tasks",
                    count: totalCount,
                    isSelected: workspace == .tasks
                ) {
                    selectWorkspace(.tasks)
                }

                V2RailWorkspaceButton(
                    systemImage: "cpu",
                    label: "All agents",
                    count: totalAgentsCount,
                    isSelected: workspace == .agents
                ) {
                    selectWorkspace(.agents)
                }

                V2RailWorkspaceButton(
                    systemImage: "brain.head.profile",
                    label: "Learning",
                    count: learningPendingCount,
                    isSelected: workspace == .learning,
                    showPendingDot: learningPendingCount > 0 && workspace != .learning
                ) {
                    selectWorkspace(.learning)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .padding(.bottom, 10)
            .frame(width: 50)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(V2Theme.border)
                    .frame(width: 1)
            }

            // Views + filters + 1-line connections summary panel
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if workspace == .projects, let onCreateProject {
                        createSidebarPrimaryButton(
                            title: "Create Project",
                            helpText: "Create a new project with goals and autonomy level",
                            action: onCreateProject
                        )
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                    } else if workspace == .agents, let onCreateAgent {
                        createSidebarPrimaryButton(
                            title: "Create Agent",
                            helpText: "Create a new agent via conversational chatbot",
                            action: onCreateAgent
                        )
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                    }

                    let hasTopCTA = (workspace == .projects && onCreateProject != nil)
                        || (workspace == .agents && onCreateAgent != nil)
                    searchBar
                        .padding(.horizontal, 10)
                        .padding(.top, hasTopCTA ? 0 : 10)

                    railWorkspaceTitleRow
                        .padding(.horizontal, 12)

                    VStack(alignment: .leading, spacing: 16) {
                        switch workspace {
                        case .projects:
                            projectsTreeSection
                        case .tasks:
                            filtersSection
                        case .agents:
                            agentsTreeSection
                        case .learning:
                            railLearningViews
                            learningCategoriesSection
                        }

                        if hasActiveFilters {
                            clearFiltersButton
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    private var railWorkspaceTitleRow: some View {
        let title: String
        let count: Int
        let isAllSelected: Bool
        switch workspace {
        case .projects:
            title = "Projects"
            count = projects.count
            isAllSelected = (selectedProjectGoalID == nil)
        case .tasks:
            title = "All tasks"
            count = totalCount
            isAllSelected = (viewSelection == .all)
        case .agents:
            title = "Agents"
            count = agentEntries.count
            isAllSelected = (selectedAgentTaskID == nil)
        case .learning:
            title = "Learning"
            count = learningPendingCount
            isAllSelected = (learningTab == .pending && learningCategory == nil)
        }

        return Button {
            withAnimation(V2Theme.snappy) {
                switch workspace {
                case .projects:
                    selectedProjectGoalID = nil
                    if expandedProjectIDs.isEmpty {
                        expandedProjectIDs = Set(projects.filter { !$0.goals.isEmpty }.map(\.id))
                    } else {
                        expandedProjectIDs.removeAll()
                    }
                case .tasks:
                    viewSelection = .all
                case .agents:
                    selectedAgentTaskID = nil
                    if expandedAgentIDs.isEmpty {
                        expandedAgentIDs = Set(agentEntries.filter { !(agentTasksByID[$0.id] ?? []).isEmpty }.map(\.id))
                    } else {
                        expandedAgentIDs.removeAll()
                    }
                case .learning:
                    learningTab = .pending
                    learningCategory = nil
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isAllSelected ? V2Theme.textPrimary : V2Theme.textSecondary)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show \(title)")
    }

    private func selectWorkspace(_ next: V2WorkspaceSection) {
        withAnimation(V2Theme.snappy) {
            if workspace == next {
                switch next {
                case .projects: selectedProjectGoalID = nil
                case .tasks: viewSelection = .all
                case .agents: agentFacets.platform = nil
                case .learning:
                    learningTab = .pending
                    learningCategory = nil
                }
            } else {
                workspace = next
            }
        }
    }

    // MARK: - Classic Sidebar Body (Optional from Layout Menu)

    private var classicBody: some View {
        let hasTopCTA = (workspace == .projects && onCreateProject != nil)
            || (workspace == .agents && onCreateAgent != nil)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                if workspace == .projects, let onCreateProject {
                    createSidebarPrimaryButton(
                        title: "Create Project",
                        helpText: "Create a new project with goals and autonomy level",
                        action: onCreateProject
                    )
                    .padding(.top, 10)
                } else if workspace == .agents, let onCreateAgent {
                    createSidebarPrimaryButton(
                        title: "Create Agent",
                        helpText: "Create a new agent via conversational chatbot",
                        action: onCreateAgent
                    )
                    .padding(.top, 10)
                }

                searchBar
                    .padding(.top, hasTopCTA ? 0 : 10)

                VStack(alignment: .leading, spacing: 2) {
                    sectionTitle("VIEWS")
                        .padding(.bottom, 3)

                    workspaceSwitcherRow
                        .padding(.bottom, 4)

                    switch workspace {
                    case .projects:
                        EmptyView()
                    case .tasks:
                        EmptyView()
                    case .agents:
                        EmptyView()
                    case .learning:
                        railLearningViews
                    }
                }

                switch workspace {
                case .projects:
                    projectsTreeSection
                case .tasks:
                    filtersSection
                case .agents:
                    agentsTreeSection
                case .learning:
                    learningCategoriesSection
                }

                if hasActiveFilters {
                    clearFiltersButton
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Primary Sidebar Creation CTA (Create Project / Create Agent)

    private func createSidebarPrimaryButton(
        title: String,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 31)
            .background(V2Theme.focusBlue, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    // MARK: - Expandable Projects -> Nested Goals Tree

    private var projectsTreeSection: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredProjects: [(project: V2Project, goals: [V2ProjectGoal], forceExpand: Bool)] = projects.compactMap { proj in
            guard !q.isEmpty else {
                return (proj, proj.goals, false)
            }
            let projMatches = proj.name.lowercased().contains(q)
                || proj.summary.lowercased().contains(q)
                || proj.leadAgent.lowercased().contains(q)
                || proj.autonomyLevel.rawValue.lowercased().contains(q)
            let matchingGoals = proj.goals.filter { $0.title.lowercased().contains(q) || $0.ownerAgent.lowercased().contains(q) }
            if projMatches {
                return (proj, matchingGoals.isEmpty ? proj.goals : matchingGoals, !matchingGoals.isEmpty)
            }
            if !matchingGoals.isEmpty {
                return (proj, matchingGoals, true)
            }
            return nil
        }

        return VStack(alignment: .leading, spacing: 3) {
            if filteredProjects.isEmpty {
                Text(q.isEmpty ? "No active projects yet." : "No matching projects.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                ForEach(filteredProjects, id: \.project.id) { entry in
                    let proj = entry.project
                    let goals = entry.goals
                    let isSelectedProj = (selectedProjectID == proj.id)
                    let isExpanded = entry.forceExpand || expandedProjectIDs.contains(proj.id)
                    let isLive = liveProjectIDs.contains(proj.id)
                    let openCount = projectTaskCounts[proj.id] ?? 0

                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            withAnimation(V2Theme.snappy) {
                                if selectedProjectID == proj.id && selectedProjectGoalID == nil {
                                    if !goals.isEmpty {
                                        if expandedProjectIDs.contains(proj.id) {
                                            expandedProjectIDs.remove(proj.id)
                                        } else {
                                            expandedProjectIDs.insert(proj.id)
                                        }
                                    }
                                } else {
                                    selectedProjectID = proj.id
                                    selectedProjectGoalID = nil
                                    if !goals.isEmpty {
                                        expandedProjectIDs.insert(proj.id)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                ZStack(alignment: .bottomTrailing) {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(proj.accentColor.opacity(0.16))
                                        .frame(width: 22, height: 22)
                                        .overlay(
                                            Image(systemName: proj.icon)
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(proj.accentColor)
                                        )
                                    if isLive {
                                        Circle()
                                            .fill(Color(red: 0.14, green: 0.65, blue: 0.42))
                                            .frame(width: 6.5, height: 6.5)
                                            .overlay(Circle().strokeBorder(V2Theme.sidebarBackground, lineWidth: 1))
                                            .offset(x: 2, y: 2)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(proj.name)
                                        .font(.system(size: 12.5, weight: isSelectedProj ? .semibold : .medium))
                                        .foregroundStyle(isSelectedProj ? V2Theme.textPrimary : V2Theme.textSecondary)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(proj.autonomyLevel.rawValue)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(proj.autonomyLevel.tintColor)
                                        Text("· \(proj.averageProgress)%")
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundStyle(V2Theme.textTertiary)
                                        if openCount > 0 {
                                            Text("· \(openCount)t")
                                                .font(.system(size: 9.5).monospacedDigit())
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                    }
                                }

                                Spacer(minLength: 2)

                                if !goals.isEmpty {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.textTertiary)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .background(
                                (isSelectedProj && selectedProjectGoalID == nil) ? V2Theme.surfaceRaised : Color.clear,
                                in: RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isExpanded && !goals.isEmpty {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(goals) { goal in
                                    let isGoalSelected = (selectedProjectID == proj.id && selectedProjectGoalID == goal.id)
                                    Button {
                                        withAnimation(V2Theme.snappy) {
                                            selectedProjectID = proj.id
                                            selectedProjectGoalID = goal.id
                                            expandedProjectIDs.insert(proj.id)
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(goal.status.tintColor)
                                                .frame(width: 5.5, height: 5.5)
                                            Text(goal.title)
                                                .font(.system(size: 11.5, weight: isGoalSelected ? .semibold : .regular))
                                                .foregroundStyle(isGoalSelected ? V2Theme.textPrimary : V2Theme.textSecondary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text("\(goal.progress)%")
                                                .font(.system(size: 10).monospacedDigit())
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 5)
                                        .background(
                                            isGoalSelected ? V2Theme.surfaceRaised : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.leading, 14)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(V2Theme.borderStrong.opacity(0.65))
                                    .frame(width: 1)
                                    .padding(.leading, 12)
                                    .padding(.vertical, 3)
                            }
                            .padding(.bottom, 3)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Search

    private var searchBar: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        return HStack(spacing: 7) {
            Image(systemName: "magnifyimmglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(searchFocused ? V2Theme.textPrimary : V2Theme.textTertiary)
            TextField(
                "",
                text: $query,
                prompt: Text(
                    workspace == .projects
                        ? "Search projects or goals"
                        : (workspace == .tasks
                            ? "Search tasks"
                            : (workspace == .agents ? "Search agents or tasks" : "Search learning"))
                )
                .foregroundStyle(V2Theme.textTertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(V2Theme.textPrimary)
            .focused($searchFocused)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 30)
        .padding(.horizontal, 9)
        .background(V2Theme.surfaceSubtle, in: shape)
        .overlay(
            shape.strokeBorder(
                searchFocused ? V2Theme.focusBlue.opacity(0.75) : V2Theme.border,
                lineWidth: searchFocused ? 1.25 : 1
            )
        )
    }

    // MARK: - Expandable Agents -> Nested Tasks Tree

    private var agentsTreeSection: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredAgents: [(agent: V2AgentEntry, tasks: [TodoItem], forceExpand: Bool)] = agentEntries.compactMap { entry in
            let allTasks = agentTasksByID[entry.id] ?? []
            guard !q.isEmpty else {
                return (entry, allTasks, false)
            }
            let agentMatches = entry.displayName.lowercased().contains(q)
                || entry.shortSummary.lowercased().contains(q)
                || entry.roleCategory.label.lowercased().contains(q)
            let matchingTasks = allTasks.filter { task in
                task.title.lowercased().contains(q)
                    || (task.client?.lowercased().contains(q) ?? false)
            }
            if agentMatches {
                return (entry, matchingTasks.isEmpty ? allTasks : matchingTasks, !matchingTasks.isEmpty)
            }
            if !matchingTasks.isEmpty {
                return (entry, matchingTasks, true)
            }
            return nil
        }

        return VStack(alignment: .leading, spacing: 2) {
            if filteredAgents.isEmpty {
                Text("No matching agents or tasks")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else {
                ForEach(filteredAgents, id: \.agent.id) { item in
                    let agent = item.agent
                    let tasks = item.tasks
                    let isExpanded = item.forceExpand || expandedAgentIDs.contains(agent.id)
                    let isAgentSelected = (selectedAgentID == agent.id) && (selectedAgentTaskID == nil)

                    V2SidebarAgentConversationRow(
                        agent: agent,
                        taskCount: tasks.count,
                        isSelected: isAgentSelected,
                        isExpanded: isExpanded,
                        onSelect: {
                            withAnimation(V2Theme.snappy) {
                                if selectedAgentID == agent.id && selectedAgentTaskID == nil {
                                    if !tasks.isEmpty {
                                        if expandedAgentIDs.contains(agent.id) {
                                            expandedAgentIDs.remove(agent.id)
                                        } else {
                                            expandedAgentIDs.insert(agent.id)
                                        }
                                    }
                                } else {
                                    selectedAgentID = agent.id
                                    selectedAgentTaskID = nil
                                    if !tasks.isEmpty {
                                        expandedAgentIDs.insert(agent.id)
                                    }
                                }
                            }
                        },
                        onEditProfile: {
                            selectedAgentID = agent.id
                            onEditAgentProfile(agent)
                        }
                    )

                    if isExpanded && !tasks.isEmpty {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(tasks) { task in
                                let effStatus = model.effectiveStatus(for: task)
                                let age = V2AgentTaskMapper.relativeAgeLabel(for: task, record: model.records[task.id])
                                V2SidebarAgentTaskRow(
                                    title: V2PlainText.humanize(task.title),
                                    statusColor: V2Theme.statusColor(effStatus),
                                    isActiveStatus: effStatus == .inProgress,
                                    ageLabel: age,
                                    isSelected: selectedAgentTaskID == task.id
                                ) {
                                    withAnimation(V2Theme.snappy) {
                                        selectedAgentID = agent.id
                                        selectedAgentTaskID = task.id
                                        expandedAgentIDs.insert(agent.id)
                                    }
                                }
                            }
                        }
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(V2Theme.borderStrong.opacity(0.65))
                                .frame(width: 1)
                                .padding(.leading, 12)
                                .padding(.vertical, 3)
                        }
                        .padding(.bottom, 4)
                    }
                }
            }
        }
    }

    // MARK: - View Lists

    private var railAgentViews: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(agentPlatformCounts, id: \.platform) { entry in
                V2SidebarPlatformRow(
                    platform: entry.platform,
                    count: entry.count,
                    isSelected: agentFacets.platform?.caseInsensitiveCompare(entry.platform) == .orderedSame
                ) {
                    withAnimation(V2Theme.snappy) {
                        if agentFacets.platform?.caseInsensitiveCompare(entry.platform) == .orderedSame {
                            agentFacets.platform = nil
                        } else {
                            agentFacets.platform = entry.platform
                        }
                    }
                }
            }
        }
    }

    private var railLearningViews: some View {
        VStack(alignment: .leading, spacing: 1) {
            V2SidebarRow(
                title: "Questions for you",
                count: learningPendingCount,
                dotColor: V2Theme.focusBlue,
                systemImage: nil,
                pulsingDot: learningPendingCount > 0,
                isSelected: learningTab == .pending
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .pending }
            }

            V2SidebarRow(
                title: "Taste Lab (A/B)",
                count: V2TasteLabCatalog.all.count,
                dotColor: Color(red: 0.65, green: 0.42, blue: 0.98),
                systemImage: nil,
                isSelected: learningTab == .tasteLab
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .tasteLab }
            }

            V2SidebarRow(
                title: "Founder Lab & Goals",
                count: V2FounderLabCatalog.seedChallenges.count,
                dotColor: V2Theme.revisionOrange,
                systemImage: nil,
                isSelected: learningTab == .founderLab
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .founderLab }
            }

            V2SidebarRow(
                title: "Answered",
                count: learningAnsweredCount,
                dotColor: V2Theme.doneGreen,
                systemImage: nil,
                isSelected: learningTab == .answered
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .answered }
            }

            V2SidebarRow(
                title: "Learned rules",
                count: learningRulesCount,
                dotColor: nil,
                systemImage: "brain.head.profile",
                isSelected: learningTab == .learnedRules
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .learnedRules }
            }

            V2SidebarRow(
                title: "All questions",
                count: learningTotalCount,
                dotColor: nil,
                systemImage: "tray.full",
                isSelected: learningTab == .all
            ) {
                withAnimation(V2Theme.snappy) { learningTab = .all }
            }
        }
    }

    @ViewBuilder
    private var learningCategoriesSection: some View {
        if !learningCategories.isEmpty && learningTab != .learnedRules && learningTab != .tasteLab && learningTab != .founderLab {
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle("TOPICS")
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                ForEach(learningCategories, id: \.self) { category in
                    V2SidebarRow(
                        title: category,
                        count: 0,
                        dotColor: nil,
                        systemImage: "tag",
                        showZeroCount: false,
                        isSelected: learningCategory == category
                    ) {
                        withAnimation(V2Theme.snappy) {
                            learningCategory = (learningCategory == category) ? nil : category
                        }
                    }
                }
            }
        }
    }

    // MARK: - Filters

    private var prioritySelectionBinding: Binding<Set<TodoPriority>> {
        Binding(
            get: { Set(facets.priorities.compactMap { $0 }) },
            set: { newValue in
                facets.priorities = Set(newValue.map(Optional.some))
            }
        )
    }

    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("FILTERS")
                .padding(.horizontal, 4)

            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    filterCell("Source") {
                        V2FilterDropdown(
                            values: availableOrigins,
                            selection: $facets.origins,
                            label: { $0.label },
                            triggerIcon: { SourceIcon(origin: $0, gmailBacked: $0 == .email) },
                            menuImage: { V2SourceIconCache.shared.menuImage(for: SourceIcon(origin: $0, gmailBacked: $0 == .email)) }
                        )
                    }
                    filterCell("Type") {
                        V2FilterDropdown(
                            values: TaskKind.allCases,
                            selection: $facets.kinds,
                            label: { $0.label }
                        )
                    }
                }

                HStack(alignment: .top, spacing: 6) {
                    filterCell("Clients") {
                        V2FilterDropdown(
                            values: clients,
                            selection: $facets.clients,
                            label: { $0 }
                        )
                    }
                    filterCell("Priority") {
                        V2FilterDropdown(
                            values: TodoPriority.allCases,
                            selection: prioritySelectionBinding,
                            label: { $0.rawValue.capitalized },
                            triggerDotColor: { V2Theme.priorityColor($0) }
                        )
                    }
                }

                HStack(alignment: .top, spacing: 6) {
                    filterCell("Date added") {
                        V2DateAddedDropdown(selection: $facets.dateAdded)
                    }
                    filterCell("Status") {
                        V2StatusViewDropdown(
                            viewSelection: $viewSelection,
                            statusCounts: statusCounts,
                            totalCount: totalCount,
                            revisionRequestedCount: revisionRequestedCount,
                            archivedCount: archivedCount
                        )
                    }
                }

                if !projects.isEmpty {
                    filterCell("Project") {
                        V2FilterDropdown(
                            values: projects.map(\.id),
                            selection: $facets.projectIDs,
                            label: { pid in
                                projects.first(where: { $0.id == pid })?.name ?? pid
                            },
                            triggerDotColor: { pid in
                                projects.first(where: { $0.id == pid })?.accentColor ?? V2Theme.focusBlue
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var agentsFiltersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("FILTERS")
                .padding(.horizontal, 4)

            VStack(spacing: 8) {
                filterCell("Role") {
                    V2FilterDropdown(
                        values: availableAgentRoles,
                        selection: $agentFacets.roles,
                        label: { $0.label },
                        triggerDotColor: { $0.tintColor }
                    )
                }

                filterCell("Purpose") {
                    V2FilterDropdown(
                        values: availableAgentPurposes,
                        selection: $agentFacets.purposes,
                        label: { $0.label }
                    )
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private func filterCell<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(V2Theme.textTertiary)
                .lineLimit(1)
                .padding(.leading, 2)
            content()
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var clearFiltersButton: some View {
        V2GhostButton(title: "Clear filters", systemImage: "xmark.circle", compact: true) {
            withAnimation(V2Theme.snappy) {
                switch workspace {
                case .projects:
                    selectedProjectGoalID = nil
                case .tasks:
                    facets = V2Facets()
                    viewSelection = .all
                case .agents: agentFacets = V2AgentFacets()
                case .learning: learningCategory = nil
                }
                query = ""
            }
        }
        .padding(.horizontal, 2)
    }

    private var workspaceSwitcherRow: some View {
        V2WorkspaceSwitcherDropdown(
            workspace: $workspace,
            projectsCount: projects.count,
            tasksCount: totalCount,
            agentsCount: workspace == .agents ? filteredAgentsCount : totalAgentsCount,
            allAgentsTotalCount: totalAgentsCount,
            learningPendingCount: learningPendingCount,
            isSelected: (workspace == .projects && selectedProjectGoalID == nil)
                || (workspace == .tasks && viewSelection == .all)
                || (workspace == .agents && agentFacets.platform == nil)
                || (workspace == .learning && learningTab == .pending && learningCategory == nil),
            onSelectProjects: {
                withAnimation(V2Theme.snappy) {
                    workspace = .projects
                    selectedProjectGoalID = nil
                }
            },
            onSelectTasks: {
                withAnimation(V2Theme.snappy) {
                    workspace = .tasks
                    viewSelection = .all
                }
            },
            onSelectAgents: {
                withAnimation(V2Theme.snappy) {
                    workspace = .agents
                    agentFacets.platform = nil
                }
            },
            onSelectLearning: {
                withAnimation(V2Theme.snappy) {
                    workspace = .learning
                    learningTab = .pending
                    learningCategory = nil
                }
            }
        )
    }

    // MARK: - Bottom Footer Band

    private var bottomFooter: some View {
        HStack(spacing: 8) {
            V2SidebarSettingsButton(model: model, action: onOpenConnections)
            Spacer(minLength: 4)
            V2GhostButton(
                title: model.syncing ? "Syncing..." : "Sync now",
                systemImage: "arrow.trianglehead.2.clockwise",
                compact: true,
                disabled: model.syncing
            ) {
                model.syncNow()
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(V2Theme.sectionHeader)
            .tracking(0.6)
            .foregroundStyle(V2Theme.textTertiary)
    }
}

// MARK: - Expandable Agents Tree Rows

private struct V2SidebarAgentConversationRow: View {
    let agent: V2AgentEntry
    let taskCount: Int
    let isSelected: Bool
    let isExpanded: Bool
    let onSelect: () -> Void
    let onEditProfile: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        Button(action: onSelect) {
            HStack(spacing: 8) {
                V2AgentAvatarView(
                    agentName: agent.rawName.isEmpty ? agent.displayName : agent.rawName,
                    size: 21,
                    showBorder: false
                )

                Text(agent.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if taskCount > 0 {
                    Text("\(taskCount)")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 19, minHeight: 17)
                        .background(V2Theme.focusBlue, in: Capsule())
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5.5)
            .background(
                isSelected
                    ? V2Theme.surfaceRaised
                    : (hovered ? V2Theme.surfaceRaised.opacity(0.65) : Color.clear),
                in: shape
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
        }
        .contextMenu {
            Button("Open direct chat") { onSelect() }
            Button("Edit agent with chat...") { onEditProfile() }
        }
    }
}

private struct V2SidebarAgentTaskRow: View {
    let title: String
    let statusColor: Color
    let isActiveStatus: Bool
    let ageLabel: String
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Button(action: onSelect) {
            HStack(spacing: 6) {
                V2StatusDot(color: statusColor, size: 6.5)

                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(ageLabel)
                    .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize()
            }
            .padding(.leading, 7)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(
                isSelected
                    ? V2Theme.surfaceRaised
                    : (hovered ? V2Theme.surfaceRaised.opacity(0.55) : Color.clear),
                in: shape
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
        }
    }
}

// MARK: - Left Workspace Rail Button

private struct V2RailWorkspaceButton: View {
    let systemImage: String
    let label: String
    let count: Int
    let isSelected: Bool
    var showPendingDot: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .frame(width: 36, height: 36)
                    .background(
                        (isSelected || hovered) ? V2Theme.surfaceRaised : Color.clear,
                        in: shape
                    )
                    .contentShape(shape)

                if showPendingDot {
                    Circle()
                        .fill(V2Theme.focusBlue)
                        .frame(width: 6.5, height: 6.5)
                        .overlay(Circle().strokeBorder(V2Theme.sidebarBackground, lineWidth: 1.2))
                        .offset(x: -5, y: 5)
                }
            }
        }
        .buttonStyle(.plain)
        .help("\(label) (\(count))")
        .accessibilityLabel(label)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Sidebar Bottom Settings Trigger

struct V2SidebarSettingsButton: View {
    let model: V2Model
    let action: () -> Void

    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var storedGmailAccount: String?
    @State private var hovered = false

    private var gmailConnected: Bool {
        V2ConnectionsHelper.normalizedAccount(storedGmailAccount) != nil
    }

    private var slackLevel: V2ConnectionLevel {
        let accounts = V2SlackAccounts.shared
        let workspaces = accounts.workspaces
        if workspaces.isEmpty { return .attention }
        return workspaces.contains(where: { accounts.isUsable($0) }) ? .ok : .broken
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
        let levels: [(String, V2ConnectionLevel, String)] = [
            ("Notion", model.notionLevel, model.notionSidebarDetail),
            ("Gmail", gmailConnected ? .ok : .broken, gmailConnected ? "Connected" : "Not connected"),
            ("Slack", slackLevel, slackLevel == .ok ? "Connected" : "Needs attention"),
            ("Fireflies", V2FirefliesService.shared.level, V2FirefliesService.shared.sidebarDetail),
            ("Agents", model.agentRouting.level, model.agentRouting.sidebarDetail)
        ]
        let okCount = levels.filter { $0.1 == .ok }.count
        let anyBroken = levels.contains { $0.1 == .broken }
        let dotColor: Color = anyBroken
            ? V2Theme.dangerRed
            : (okCount == levels.count ? V2Theme.doneGreen : V2Theme.revisionOrange)
        let tooltip = "Settings (⌘,) - Theme, AI usage & connections (\(okCount)/\(levels.count) connected)\n"
            + levels.map { "\($0.0): \(V2PlainText.humanize($0.2))" }.joined(separator: "\n")

        Button(action: action) {
            HStack(spacing: 6.5) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                Text("Settings")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                V2StatusDot(color: dotColor, size: 5.5)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                hovered ? V2Theme.surfaceRaised : Color.clear,
                in: shape
            )
            .overlay(
                shape.strokeBorder(hovered ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel("Settings, \(okCount) of \(levels.count) connected")
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Bottom-Right Settings & Integrations Trigger

struct V2SettingsFloatingButton: View {
    let model: V2Model
    let action: () -> Void

    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var storedGmailAccount: String?
    @State private var hovered = false

    private var gmailConnected: Bool {
        V2ConnectionsHelper.normalizedAccount(storedGmailAccount) != nil
    }

    private var slackLevel: V2ConnectionLevel {
        let accounts = V2SlackAccounts.shared
        let workspaces = accounts.workspaces
        if workspaces.isEmpty { return .attention }
        return workspaces.contains(where: { accounts.isUsable($0) }) ? .ok : .broken
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let levels: [(String, V2ConnectionLevel, String)] = [
            ("Notion", model.notionLevel, model.notionSidebarDetail),
            ("Gmail", gmailConnected ? .ok : .broken, gmailConnected ? "Connected" : "Not connected"),
            ("Slack", slackLevel, slackLevel == .ok ? "Connected" : "Needs attention"),
            ("Fireflies", V2FirefliesService.shared.level, V2FirefliesService.shared.sidebarDetail),
            ("Agents", model.agentRouting.level, model.agentRouting.sidebarDetail)
        ]
        let okCount = levels.filter { $0.1 == .ok }.count
        let anyBroken = levels.contains { $0.1 == .broken }
        let dotColor: Color = anyBroken
            ? V2Theme.dangerRed
            : (okCount == levels.count ? V2Theme.doneGreen : V2Theme.revisionOrange)
        let tooltip = "Settings & Integrations (\(okCount)/\(levels.count) connected)\n"
            + levels.map { "\($0.0): \(V2PlainText.humanize($0.2))" }.joined(separator: "\n")

        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                Text("Settings")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                V2StatusDot(color: dotColor, size: 6)
            }
            .frame(height: 32)
            .padding(.horizontal, 11)
            .background(V2Theme.surface, in: shape)
            .overlay(shape.strokeBorder(hovered ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
            .shadow(
                color: hovered ? V2Theme.cardHoverShadow : V2Theme.cardShadow,
                radius: hovered ? 10 : 6,
                y: hovered ? 4 : 2
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityLabel("Settings and Integrations, \(okCount) of \(levels.count) connected")
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Workspace Switcher Dropdown (Classic Layout)

private struct V2WorkspaceSwitcherDropdown: View {
    @Binding var workspace: V2WorkspaceSection
    let projectsCount: Int
    let tasksCount: Int
    let agentsCount: Int
    let allAgentsTotalCount: Int
    let learningPendingCount: Int
    let isSelected: Bool
    let onSelectProjects: () -> Void
    let onSelectTasks: () -> Void
    let onSelectAgents: () -> Void
    let onSelectLearning: () -> Void

    @State private var hovered = false

    private var activeCount: Int {
        switch workspace {
        case .projects: return projectsCount
        case .tasks: return tasksCount
        case .agents: return agentsCount
        case .learning: return learningPendingCount
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Menu {
            Toggle(isOn: Binding(
                get: { workspace == .projects },
                set: { _ in onSelectProjects() }
            )) {
                Label("Projects (\(projectsCount))", systemImage: "target")
            }

            Toggle(isOn: Binding(
                get: { workspace == .tasks },
                set: { _ in onSelectTasks() }
            )) {
                Label("All tasks (\(tasksCount))", systemImage: "square.grid.2x2")
            }

            Toggle(isOn: Binding(
                get: { workspace == .agents },
                set: { _ in onSelectAgents() }
            )) {
                Label("All agents (\(allAgentsTotalCount))", systemImage: "cpu")
            }

            Toggle(isOn: Binding(
                get: { workspace == .learning },
                set: { _ in onSelectLearning() }
            )) {
                Label("Learning (\(learningPendingCount) questions)", systemImage: "brain.head.profile")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: workspace.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .frame(width: 14)

                Text(workspace.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("\(activeCount)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .frame(height: 34)
            .padding(.horizontal, 10)
            .background(
                (isSelected ? V2Theme.surfaceRaised : (hovered ? V2Theme.surfaceSubtle : V2Theme.surface)),
                in: shape
            )
            .overlay(shape.strokeBorder(hovered ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Switch between All tasks, All agents, and Learning")
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Minimalist Borderless Sidebar Rows

private struct V2SidebarPlatformRow: View {
    let platform: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button(action: action) {
            HStack(spacing: 8) {
                V2SourceIconView(SourceIcon(source: platform), size: 12.5)
                    .frame(width: 14)
                Text(platform)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textTertiary)
            }
            .frame(height: 30)
            .padding(.horizontal, 8)
            .background(
                (isSelected || hovered) ? V2Theme.surfaceRaised : Color.clear,
                in: shape
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

private struct V2SidebarRow: View {
    let title: String
    let count: Int
    let dotColor: Color?
    let systemImage: String?
    var pulsingDot: Bool = false
    var showZeroCount: Bool = true
    let isSelected: Bool
    var isDropTargeted: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button(action: action) {
            HStack(spacing: 8) {
                if let dotColor {
                    if pulsingDot {
                        V2PulsingDot(color: dotColor, size: 6.5)
                            .frame(width: 14)
                    } else {
                        V2StatusDot(color: dotColor, size: 6.5)
                            .frame(width: 14)
                    }
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                        .frame(width: 14)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if showZeroCount || count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textTertiary)
                }
            }
            .frame(height: 30)
            .padding(.horizontal, 8)
            .background(backgroundFill, in: shape)
            .overlay(
                shape.strokeBorder(
                    isDropTargeted ? V2Theme.focusBlue : Color.clear,
                    lineWidth: isDropTargeted ? 1.5 : 0
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }

    private var backgroundFill: Color {
        if isDropTargeted { return V2Theme.focusBlue.opacity(0.16) }
        if isSelected || hovered { return V2Theme.surfaceRaised }
        return .clear
    }
}

// MARK: - Unified Pure-White Filter & Status Dropdowns

private struct V2DropdownOptionRow: View {
    let title: String
    var count: Int? = nil
    var dotColor: Color? = nil
    var sourceIcon: SourceIcon? = nil
    var systemImage: String? = nil
    let isSelected: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let sourceIcon {
                    V2SourceIconView(sourceIcon, size: 13)
                        .frame(width: 14)
                } else if let dotColor {
                    V2StatusDot(color: dotColor, size: 6.5)
                        .frame(width: 14)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .frame(width: 14)
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (hovered ? V2Theme.borderSubtle : Color.clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovered = inside
        }
    }
}

private struct V2FilterDropdown<Value: Hashable & Sendable>: View {
    let values: [Value]
    @Binding var selection: Set<Value>
    let label: (Value) -> String
    var triggerIcon: (Value) -> SourceIcon? = { _ in nil }
    var triggerDotColor: (Value) -> Color? = { _ in nil }
    var menuImage: (Value) -> NSImage? = { _ in nil }

    @State private var hovered = false
    @State private var isPresented = false

    private var displayLabel: String {
        if selection.isEmpty { return "All" }
        if selection.count == 1, let single = selection.first { return label(single) }
        return "\(selection.count) selected"
    }

    private var selectedIcon: SourceIcon? {
        guard selection.count == 1, let single = selection.first else { return nil }
        return triggerIcon(single)
    }

    private var selectedDotColor: Color? {
        guard selection.count == 1, let single = selection.first else { return nil }
        return triggerDotColor(single)
    }

    private var isFiltered: Bool { !selection.isEmpty }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4.5) {
                if let selectedIcon {
                    V2SourceIconView(selectedIcon, size: 11.5)
                } else if let selectedDotColor {
                    V2StatusDot(color: selectedDotColor, size: 5.5)
                }
                Text(displayLabel)
                    .font(.system(size: 11.5, weight: isFiltered ? .medium : .regular))
                    .foregroundStyle(isFiltered || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .frame(height: 30)
            .padding(.horizontal, 8)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isFiltered ? V2Theme.focusBlue.opacity(0.45) : (hovered || isPresented ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ScrollView(.vertical, showsIndicators: values.count > 9) {
                VStack(alignment: .leading, spacing: 2) {
                    V2DropdownOptionRow(title: "All", isSelected: selection.isEmpty) {
                        withAnimation(V2Theme.snappy) { selection = [] }
                        isPresented = false
                    }
                    if !values.isEmpty {
                        Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 3)
                        ForEach(values, id: \.self) { value in
                            V2DropdownOptionRow(
                                title: label(value),
                                dotColor: triggerDotColor(value),
                                sourceIcon: triggerIcon(value),
                                isSelected: selection.contains(value)
                            ) {
                                withAnimation(V2Theme.snappy) {
                                    selection = selection == [value] ? [] : [value]
                                }
                                isPresented = false
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(width: 210)
            .frame(maxHeight: 300)
            .background(V2Theme.surface)
        }
    }
}

private struct V2DateAddedDropdown: View {
    @Binding var selection: V2DateAddedRange?
    @State private var hovered = false
    @State private var isPresented = false

    private var displayLabel: String { selection?.label ?? "All time" }
    private var isFiltered: Bool { selection != nil }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: "calendar")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isFiltered ? V2Theme.focusBlue : V2Theme.textTertiary)
                Text(displayLabel)
                    .font(.system(size: 11.5, weight: isFiltered ? .medium : .regular))
                    .foregroundStyle(isFiltered || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .frame(height: 30)
            .padding(.horizontal, 8)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isFiltered ? V2Theme.focusBlue.opacity(0.45) : (hovered || isPresented ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                V2DropdownOptionRow(title: "All time", isSelected: selection == nil) {
                    withAnimation(V2Theme.snappy) { selection = nil }
                    isPresented = false
                }
                Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 3)
                ForEach(V2DateAddedRange.allCases, id: \.self) { range in
                    V2DropdownOptionRow(title: range.label, isSelected: selection == range) {
                        withAnimation(V2Theme.snappy) { selection = range }
                        isPresented = false
                    }
                }
            }
            .padding(6)
            .frame(width: 196)
            .background(V2Theme.surface)
        }
    }
}

private struct V2StatusViewDropdown: View {
    @Binding var viewSelection: V2ViewSelection
    let statusCounts: [TodoStatus: Int]
    let totalCount: Int
    let revisionRequestedCount: Int
    let archivedCount: Int

    @State private var hovered = false
    @State private var isPresented = false

    private var isFiltered: Bool { viewSelection != .all }

    private var displayLabel: String {
        switch viewSelection {
        case .all: return "All"
        case let .status(s): return V2Theme.statusShortLabel(s)
        case .revisionRequested: return "Changes"
        case .archive: return "Archived"
        }
    }

    private var dotColor: Color? {
        switch viewSelection {
        case .all, .archive: return nil
        case let .status(s): return V2Theme.statusColor(s)
        case .revisionRequested: return V2Theme.revisionOrange
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4.5) {
                if let dotColor {
                    V2StatusDot(color: dotColor, size: 5.5)
                } else if viewSelection == .archive {
                    Image(systemName: "archivebox")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Text(displayLabel)
                    .font(.system(size: 11.5, weight: isFiltered ? .medium : .regular))
                    .foregroundStyle(isFiltered || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .frame(height: 30)
            .padding(.horizontal, 8)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isFiltered ? V2Theme.focusBlue.opacity(0.45) : (hovered || isPresented ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                V2DropdownOptionRow(
                    title: "All statuses",
                    count: totalCount,
                    isSelected: viewSelection == .all
                ) {
                    withAnimation(V2Theme.snappy) { viewSelection = .all }
                    isPresented = false
                }

                Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 3)

                ForEach(V2Filter.activeBoardStatuses, id: \.self) { status in
                    V2DropdownOptionRow(
                        title: V2Theme.statusShortLabel(status),
                        count: statusCounts[status] ?? 0,
                        dotColor: V2Theme.statusColor(status),
                        isSelected: viewSelection == .status(status)
                    ) {
                        withAnimation(V2Theme.snappy) {
                            viewSelection = (viewSelection == .status(status)) ? .all : .status(status)
                        }
                        isPresented = false
                    }
                }

                V2DropdownOptionRow(
                    title: "Changes requested",
                    count: revisionRequestedCount,
                    dotColor: V2Theme.revisionOrange,
                    isSelected: viewSelection == .revisionRequested
                ) {
                    withAnimation(V2Theme.snappy) {
                        viewSelection = (viewSelection == .revisionRequested) ? .all : .revisionRequested
                    }
                    isPresented = false
                }

                Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 3)

                V2DropdownOptionRow(
                    title: "Archived",
                    count: archivedCount,
                    systemImage: "archivebox",
                    isSelected: viewSelection == .archive
                ) {
                    withAnimation(V2Theme.snappy) {
                        viewSelection = (viewSelection == .archive) ? .all : .archive
                    }
                    isPresented = false
                }
            }
            .padding(6)
            .frame(width: 224)
            .background(V2Theme.surface)
        }
    }
}
#endif
