#if os(macOS)
import AppKit
import Observation
import os
import Shared
import SwiftUI

struct V2UndoDoneToast: Identifiable, Equatable {
    let id = UUID()
    let itemID: String
    let shortTitle: String
    let previousStatus: TodoStatus
    let wasInFullDetail: Bool
}

struct V2CreatedTaskToast: Identifiable, Equatable {
    let id = UUID()
    let pageID: String?
    let taskID: String?
    let title: String
    let assignedLabel: String?
}

/// Memoised board projection so filtering, sorting, grouping, and counts are computed
/// at most once per input change rather than on every SwiftUI body evaluation.
@MainActor
@Observable
final class V2BoardProjection {
    struct InputKey: Equatable {
        let dataVersion: Int
        let revisionVersion: Int
        let liveVersion: Int
        let notificationsVersion: Int
        let projectsVersion: Int
        let viewSelection: V2ViewSelection
        let facets: V2Facets
        let query: String
        let globalSort: V2ColumnSort
        let columnSorts: [TodoStatus: V2ColumnSort]
    }

    private var lastKey: InputKey?

    private(set) var priorities: [String: TodoPriority] = [:]
    private(set) var statusCounts: [TodoStatus: Int] = [:]
    private(set) var allTasksCount: Int = 0
    private(set) var revisionCount: Int = 0
    private(set) var archivedCount: Int = 0
    private(set) var visibleItems: [TodoItem] = []
    private(set) var visualItems: [TodoItem] = []
    private(set) var visibleGroups: [TodoStatus: [TodoItem]] = [:]
    private(set) var clients: [String] = []
    private(set) var availableOrigins: [TaskOrigin] = [.brainAgent, .claude, .codex, .email, .slack, .manual]

    func updateIfNeeded(
        model: V2Model,
        viewSelection: V2ViewSelection,
        facets: V2Facets,
        query: String,
        globalSort: V2ColumnSort = .defaultSort,
        columnSorts: [TodoStatus: V2ColumnSort] = [:],
        projectsVersion: Int = 0,
        projectIDByTaskID: [String: String] = [:]
    ) {
        let key = InputKey(
            dataVersion: model.dataVersion,
            revisionVersion: model.revisionStore.version,
            liveVersion: model.liveSessions.liveVersion,
            notificationsVersion: model.notificationCenter.version,
            projectsVersion: projectsVersion,
            viewSelection: viewSelection,
            facets: facets,
            query: query,
            globalSort: globalSort,
            columnSorts: columnSorts
        )
        guard key != lastKey else { return }
        lastKey = key

        let perfToken = V2Perf.shared.begin("FilterSort", event: "board.filter_sort")
        defer { _ = V2Perf.shared.end(perfToken, detail: "\(visibleItems.count) visible") }

        let effectivePriorities = model.effectivePriorities
        let filter = V2Filter(view: viewSelection, facets: facets, query: query)
        let statusOf: (TodoItem) -> TodoStatus = { model.effectiveStatus(for: $0) }
        // model.sortedItems is already in TaskPriority.sorted order (precomputed off-main in V2Model);
        // filtering preserves the exact ordering without calling TaskPriority on the MainActor.
        let prioritized = filter.matchingFacetItems(
            in: model.sortedItems,
            records: model.records,
            priorities: effectivePriorities,
            derivedByID: model.derivedByID,
            projectIDByTaskID: projectIDByTaskID
        )

        var nextStatusCounts: [TodoStatus: Int] = [:]
        nextStatusCounts.reserveCapacity(TodoStatus.allCases.count + 1)
        for status in TodoStatus.allCases {
            nextStatusCounts[status] = 0
        }
        nextStatusCounts[.archived] = 0
        var nextRevisionCount = 0
        for item in prioritized {
            let st = statusOf(item)
            nextStatusCounts[st, default: 0] += 1
            if st != .done && st != .archived && model.isRevisionRequested(for: item) {
                nextRevisionCount += 1
            }
        }
        // "All tasks" counter reflects open active work: Needs me + Agents working + Agent review + Waiting.
        let nextAllTasksCount = (nextStatusCounts[.needsMe] ?? 0)
            + (nextStatusCounts[.inProgress] ?? 0)
            + (nextStatusCounts[.agentReview] ?? 0)
            + (nextStatusCounts[.waiting] ?? 0)
        let nextArchivedCount = (nextStatusCounts[.done] ?? 0) + (nextStatusCounts[.archived] ?? 0)

        let nextVisible = filter.applyView(
            to: prioritized,
            records: model.records,
            isRevisionRequested: { model.revisionStore.isRevisionRequested(for: $0) },
            statusOf: statusOf
        )
        let rawGroups = Dictionary(grouping: nextVisible, by: statusOf)
        var nextVisibleGroups: [TodoStatus: [TodoItem]] = [:]
        nextVisibleGroups.reserveCapacity(rawGroups.count)
        for (status, groupItems) in rawGroups {
            let effSort = columnSorts[status] ?? globalSort
            nextVisibleGroups[status] = effSort.sorted(
                groupItems,
                records: model.records,
                priorities: effectivePriorities
            )
        }
        let nextVisual = filter.visualOrderedItems(from: nextVisible, grouped: nextVisibleGroups, statusOf: statusOf)

        let nextClients: [String]
        if facets.clients.isEmpty {
            nextClients = model.sortedClients
        } else {
            nextClients = Set(model.sortedClients)
                .union(facets.clients)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        let nextAvailableOrigins: [TaskOrigin]
        if facets.origins.isEmpty {
            nextAvailableOrigins = model.availableOrigins
        } else {
            let baseOrigins = V2Model.baseOrigins
            let presentOrigins = model.presentOrigins.union(facets.origins)
            let extraOrigins = TaskOrigin.allCases.filter { !baseOrigins.contains($0) && presentOrigins.contains($0) }
            nextAvailableOrigins = baseOrigins + extraOrigins
        }

        priorities = effectivePriorities
        statusCounts = nextStatusCounts
        allTasksCount = nextAllTasksCount
        revisionCount = nextRevisionCount
        archivedCount = nextArchivedCount
        visibleItems = nextVisible
        visualItems = nextVisual
        visibleGroups = nextVisibleGroups
        clients = nextClients
        availableOrigins = nextAvailableOrigins
    }
}

struct V2BoardView: View {
    var deepLinkRouter: V2DeepLinkRouter = .shared

    @State private var model = V2Model()
    @State private var projection = V2BoardProjection()
    @State private var workspace: V2WorkspaceSection = .tasks
    @State private var viewSelection: V2ViewSelection = .all
    @State private var facets = V2Facets()
    @State private var agentsModel = V2AgentsModel()
    @State private var agentFacets = V2AgentFacets()
    @State private var learningStore = V2LearningStore()
    @State private var learningTab: V2LearningFilterTab = .pending
    @State private var learningCategory: String? = nil
    @State private var selectedAgentID: String?
    @State private var selectedAgentTaskID: String?
    @State private var expandedAgentIDs: Set<String> = []
    @State private var showAgentRightPane = true
    @State private var fullDetailAgentID: String?
    @State private var startEditingAgentWithChat = false
    @State private var showCreateAgentModal = false
    @State private var projectsStore = V2ProjectsStore()
    @State private var selectedProjectID: String?
    @State private var selectedProjectGoalID: String?
    @State private var expandedProjectIDs: Set<String> = []
    @State private var showCreateProjectModal = false
    @State private var showGlobalSortPopover = false
    @State private var searchInput = ""
    @State private var debouncedQuery = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @AppStorage("taskBoardV2Presentation") private var presentationRaw = V2Presentation.board.rawValue
    @AppStorage("taskBoardV2AgentsPresentation") private var agentsPresentationRaw = V2AgentsPresentation.cards.rawValue
    @AppStorage("taskBoardV2SidebarVisible") private var sidebarVisible = true
    @AppStorage("taskBoardV2SortField") private var sortFieldRaw = V2SortField.priority.rawValue
    @AppStorage("taskBoardV2SortDirection") private var sortDirectionRaw = V2SortDirection.descending.rawValue
    @AppStorage("taskBoardV2ColumnSorts") private var columnSortsJSON = ""
    @AppStorage(V2SidebarLayoutMode.storageKey) private var sidebarLayoutRaw = V2SidebarLayoutMode.rail.rawValue
    @AppStorage(V2CardDensity.storageKey) private var cardDensityRaw = V2CardDensity.compact.rawValue
    @AppStorage(V2CardLabelStyle.storageKey) private var labelStyleRaw = V2CardLabelStyle.outline.rawValue

    private var sidebarLayout: V2SidebarLayoutMode {
        get { V2SidebarLayoutMode(rawValue: sidebarLayoutRaw) ?? .rail }
        nonmutating set { sidebarLayoutRaw = newValue.rawValue }
    }

    private var cardDensity: V2CardDensity {
        get { V2CardDensity(rawValue: cardDensityRaw) ?? .compact }
        nonmutating set { cardDensityRaw = newValue.rawValue }
    }

    private var cardLabelStyle: V2CardLabelStyle {
        get { V2CardLabelStyle(rawValue: labelStyleRaw) ?? .outline }
        nonmutating set { labelStyleRaw = newValue.rawValue }
    }

    @State private var selectedItemID: String?
    @State private var showRightPane = true
    @State private var fullDetailItemID: String?
    @State private var overlayNavDirection: V2NavDirection = .next
    @State private var showConnections = false
    @State private var settingsInitialTab: V2SettingsTab = .connections
    @State private var connectionsInitialSection: V2ConnectionsSection? = nil
    @State private var showChiefPanel = false
    @State private var chiefContext: V2ChiefContext? = nil
    @State private var keyMonitor: Any?
    @State private var boardToastMessage: String?
    @State private var createdTaskToast: V2CreatedTaskToast?
    @State private var createdTaskToastTask: Task<Void, Never>?
    @State private var undoDoneToast: V2UndoDoneToast?
    @State private var undoToastTask: Task<Void, Never>?

    private var presentation: V2Presentation {
        get { V2Presentation(rawValue: presentationRaw) ?? .board }
        nonmutating set { presentationRaw = newValue.rawValue }
    }

    private var agentsPresentation: V2AgentsPresentation {
        get { V2AgentsPresentation(rawValue: agentsPresentationRaw) ?? .cards }
        nonmutating set { agentsPresentationRaw = newValue.rawValue }
    }

    private var globalSort: V2ColumnSort {
        get {
            V2ColumnSort(
                field: V2SortField(rawValue: sortFieldRaw) ?? .priority,
                direction: V2SortDirection(rawValue: sortDirectionRaw) ?? .descending
            )
        }
        nonmutating set {
            sortFieldRaw = newValue.field.rawValue
            sortDirectionRaw = newValue.direction.rawValue
        }
    }

    private static let columnSortsDecodeCache = OSAllocatedUnfairLock(initialState: (raw: "", decoded: [TodoStatus: V2ColumnSort]()))

    private var columnSorts: [TodoStatus: V2ColumnSort] {
        guard !columnSortsJSON.isEmpty else { return [:] }
        let rawStr = columnSortsJSON
        if let cached = Self.columnSortsDecodeCache.withLock({ state -> [TodoStatus: V2ColumnSort]? in
            state.raw == rawStr ? state.decoded : nil
        }) {
            return cached
        }
        guard let data = rawStr.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: V2ColumnSort].self, from: data) else {
            return [:]
        }
        var out: [TodoStatus: V2ColumnSort] = [:]
        for (k, v) in raw {
            if let status = TodoStatus(rawValue: k) {
                out[status] = v
            }
        }
        let decoded = out
        Self.columnSortsDecodeCache.withLock { state in
            state = (raw: rawStr, decoded: decoded)
        }
        return decoded
    }

    private func setColumnSort(_ sort: V2ColumnSort?, for status: TodoStatus) {
        var next = columnSorts
        if let sort, sort != globalSort {
            next[status] = sort
        } else {
            next.removeValue(forKey: status)
        }
        if next.isEmpty {
            columnSortsJSON = ""
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: next.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(encoded), let str = String(data: data, encoding: .utf8) {
            columnSortsJSON = str
        }
    }

    private func clearColumnSortOverrides() {
        columnSortsJSON = ""
    }

    private func computeProjectTaskMaps(activeProjects: [V2Project]) -> (byTask: [String: String], counts: [String: Int]) {
        guard !activeProjects.isEmpty else { return ([:], [:]) }
        var byTask: [String: String] = [:]
        var counts: [String: Int] = [:]
        byTask.reserveCapacity(model.sortedItems.count)
        for item in model.sortedItems {
            if let matched = V2ProjectsStore.resolveProject(for: item, in: activeProjects) {
                byTask[item.id] = matched.id
                let effStatus = model.effectiveStatus(for: item)
                if effStatus != .done && effStatus != .archived {
                    counts[matched.id, default: 0] += 1
                }
            }
        }
        return (byTask, counts)
    }

    var body: some View {
        let _ = V2Perf.shared.incrementBodyBuild(workspace == .projects ? "projects" : (workspace == .agents ? "agents" : (presentation == .board ? "board" : "list")))
        let currentGlobalSort = globalSort
        let currentColumnSorts = columnSorts
        let activeProjects = projectsStore.projects
        let projectMaps = computeProjectTaskMaps(activeProjects: activeProjects)
        let projectIDByTaskID = projectMaps.byTask
        let projectTaskCounts = projectMaps.counts
        let liveProjectIDs: Set<String> = Set(activeProjects.compactMap { proj in
            model.liveSessions.activeByPageID.values.contains(where: { $0.isActive && proj.matches(session: $0) }) ? proj.id : nil
        })
        let selectedProject: V2Project? = selectedProjectID.flatMap { id in
            activeProjects.first(where: { $0.id == id })
        } ?? activeProjects.first

        let _ = projection.updateIfNeeded(
            model: model,
            viewSelection: viewSelection,
            facets: facets,
            query: workspace == .tasks ? debouncedQuery : "",
            globalSort: currentGlobalSort,
            columnSorts: currentColumnSorts,
            projectsVersion: projectsStore.version,
            projectIDByTaskID: projectIDByTaskID
        )

        let priorities = projection.priorities
        let statusCounts = projection.statusCounts
        let allTasksCount = projection.allTasksCount
        let revisionCount = projection.revisionCount
        let visibleItems = projection.visibleItems
        let visualItems = projection.visualItems
        let visibleGroups = projection.visibleGroups
        let headerCount = (viewSelection == .all) ? allTasksCount : visibleItems.count

        let agentTasksByID: [String: [TodoItem]] = workspace == .agents
            ? V2AgentTaskMapper.groupTasks(model.sortedItems, agents: agentsModel.entries, model: model, priorities: priorities)
            : [:]
        let orderedAgents: [V2AgentEntry] = workspace == .agents
            ? V2AgentTaskMapper.orderedAgents(agentsModel.entries, tasksByAgentID: agentTasksByID)
            : []
        let filteredAgents = workspace == .agents
            ? agentsModel.filteredEntries(facets: agentFacets, query: debouncedQuery)
            : []
        let agentPlatformCounts = workspace == .agents
            ? agentsModel.platformCounts(facets: agentFacets, query: debouncedQuery)
            : []
        let selectedAgent = selectedAgentID.flatMap { id in
            orderedAgents.first(where: { $0.id == id })
                ?? agentsModel.entries.first(where: { $0.id == id })
        } ?? orderedAgents.first

        let selectedItem = selectedItemID.flatMap { id in
            visibleItems.first(where: { $0.id == id })
                ?? model.items.first(where: { $0.id == id && $0.status != .done && $0.status != .archived })
        }

        ZStack {
            HStack(spacing: 0) {
                if sidebarVisible {
                    V2Sidebar(
                        model: model,
                        workspace: $workspace,
                        viewSelection: $viewSelection,
                        facets: $facets,
                        agentFacets: $agentFacets,
                        query: $searchInput,
                        statusCounts: statusCounts,
                        totalCount: allTasksCount,
                        revisionRequestedCount: revisionCount,
                        archivedCount: projection.archivedCount,
                        clients: projection.clients,
                        availableOrigins: projection.availableOrigins,
                        totalAgentsCount: agentsModel.entries.count,
                        filteredAgentsCount: filteredAgents.count,
                        agentPlatformCounts: agentPlatformCounts,
                        availableAgentRoles: agentsModel.availableRoles,
                        availableAgentPurposes: agentsModel.availablePurposes,
                        agentEntries: orderedAgents,
                        agentTasksByID: agentTasksByID,
                        selectedAgentID: $selectedAgentID,
                        selectedAgentTaskID: $selectedAgentTaskID,
                        expandedAgentIDs: $expandedAgentIDs,
                        onEditAgentProfile: { entry in
                            openFullAgentDetail(entry, startEditing: true)
                        },
                        onCreateAgent: {
                            withAnimation(V2Theme.snappy) {
                                showCreateAgentModal = true
                            }
                        },
                        projects: activeProjects,
                        projectTaskCounts: projectTaskCounts,
                        liveProjectIDs: liveProjectIDs,
                        projectsAtRiskCount: projectsStore.totalAtRiskGoalsCount,
                        selectedProjectID: $selectedProjectID,
                        selectedProjectGoalID: $selectedProjectGoalID,
                        expandedProjectIDs: $expandedProjectIDs,
                        onCreateProject: {
                            withAnimation(V2Theme.snappy) {
                                showCreateProjectModal = true
                            }
                        },
                        learningTab: $learningTab,
                        learningCategory: $learningCategory,
                        learningPendingCount: learningStore.counts.pending,
                        learningAnsweredCount: learningStore.counts.answered,
                        learningTotalCount: learningStore.counts.total,
                        learningRulesCount: learningStore.counts.coreRules + learningStore.counts.answered,
                        learningCategories: learningStore.availableCategories,
                        onDropToStatus: { ids, status in
                            if status == .done, ids.count == 1,
                               let id = ids.first,
                               let target = model.items.first(where: { $0.id == id }),
                               target.status != .done {
                                return markDone(target, visualItems: visualItems)
                            }
                            if status == .archived, ids.count == 1,
                               let id = ids.first,
                               let target = model.items.first(where: { $0.id == id }),
                               target.status != .archived {
                                return archiveTask(target, visualItems: visualItems)
                            }
                            return withAnimation(V2Theme.snappy) {
                                model.acceptDrop(ids, to: status)
                            }
                        },
                        onToggleSidebar: {
                            withAnimation(V2Theme.snappy) {
                                sidebarVisible.toggle()
                            }
                        },
                        onOpenConnections: {
                            connectionsInitialSection = nil
                            settingsInitialTab = .connections
                            withAnimation(V2Theme.snappy) {
                                showConnections = true
                            }
                        }
                    )
                    .transition(.move(edge: .leading))
                    .zIndex(1)
                }

                // Center main workspace
                VStack(spacing: 0) {
                    if workspace == .projects {
                        V2ProjectsWorkspaceView(
                            project: selectedProject,
                            projectsStore: projectsStore,
                            allAgents: agentsModel.entries,
                            model: model,
                            priorities: priorities,
                            selectedGoalID: $selectedProjectGoalID,
                            sidebarVisible: sidebarVisible,
                            onToggleSidebar: {
                                withAnimation(V2Theme.snappy) {
                                    sidebarVisible.toggle()
                                }
                            },
                            onCreateProject: {
                                withAnimation(V2Theme.snappy) {
                                    showCreateProjectModal = true
                                }
                            },
                            onOpenFullTaskDetail: { target in
                                openFullDetail(target)
                            },
                            onFilterTasksByProject: { proj in
                                withAnimation(V2Theme.snappy) {
                                    facets = V2Facets(projectIDs: [proj.id])
                                    viewSelection = .all
                                    workspace = .tasks
                                }
                            },
                            onOpenAgent: { agentName in
                                agentsModel.loadIfNeeded()
                                withAnimation(V2Theme.snappy) {
                                    if let matched = agentsModel.entries.first(where: {
                                        $0.displayName.caseInsensitiveCompare(agentName) == .orderedSame
                                    }) {
                                        selectedAgentID = matched.id
                                        selectedAgentTaskID = nil
                                    }
                                    workspace = .agents
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if workspace == .tasks {
                        mainHeader(count: headerCount, hasSelection: selectedItem != nil)

                        Rectangle().fill(V2Theme.border).frame(height: 1)

                        if let error = model.error {
                            errorBanner(error)
                        }

                        Group {
                            if !model.loaded && model.error == nil {
                                loadingState
                            } else if visibleItems.isEmpty {
                                emptyState
                            } else if presentation == .board {
                                boardColumnsView(groups: visibleGroups, visualItems: visualItems, priorities: priorities)
                            } else {
                                listGroupedView(groups: visibleGroups, visualItems: visualItems, priorities: priorities)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if workspace == .learning {
                        V2LearningWorkspaceView(
                            store: learningStore,
                            selectedTab: $learningTab,
                            selectedCategory: $learningCategory,
                            searchQuery: debouncedQuery,
                            sidebarVisible: sidebarVisible,
                            onToggleSidebar: {
                                withAnimation(V2Theme.snappy) {
                                    sidebarVisible.toggle()
                                }
                            },
                            onOpenSettings: {
                                connectionsInitialSection = nil
                                settingsInitialTab = .connections
                                withAnimation(V2Theme.snappy) {
                                    showConnections = true
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        V2AgentsWorkspaceView(
                            agent: selectedAgent,
                            allAgents: orderedAgents,
                            selectedTaskID: $selectedAgentTaskID,
                            agentTasks: selectedAgent.map { agentTasksByID[$0.id] ?? [] } ?? [],
                            model: model,
                            priorities: priorities,
                            assignedProjects: selectedAgent.map { projectsStore.projects(forAgentName: $0.displayName) } ?? [],
                            sidebarVisible: sidebarVisible,
                            onToggleSidebar: {
                                withAnimation(V2Theme.snappy) {
                                    sidebarVisible.toggle()
                                }
                            },
                            onMarkDone: { target in
                                _ = markDone(target, visualItems: visualItems)
                            },
                            onArchive: { target in
                                _ = archiveTask(target, visualItems: visualItems)
                            },
                            onOpenFullTaskDetail: { target in
                                openFullDetail(target)
                            },
                            onOpenFullAgentProfile: { entry, editWithChat in
                                openFullAgentDetail(entry, startEditing: editWithChat)
                            },
                            onSelectProject: { proj in
                                withAnimation(V2Theme.snappy) {
                                    selectedProjectID = proj.id
                                    selectedProjectGoalID = nil
                                    expandedProjectIDs.insert(proj.id)
                                    workspace = .projects
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(V2Theme.windowBackground)

                // Collapsible right detail pane (Tasks workspace)
                if workspace == .tasks, let selectedItem, showRightPane {
                    V2RightPane(
                        item: selectedItem,
                        model: model,
                        effectivePriority: priorities[selectedItem.id] ?? selectedItem.priority,
                        onMarkDone: { target in
                            _ = markDone(target, visualItems: visualItems)
                        },
                        onArchive: { target in
                            _ = archiveTask(target, visualItems: visualItems)
                        },
                        onOpenFullDetail: {
                            openFullDetail(selectedItem)
                        },
                        onClose: {
                            withAnimation(V2Theme.snappy) {
                                showRightPane = false
                            }
                        }
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(V2Theme.snappy, value: sidebarVisible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .allowsHitTesting(fullDetailItemID == nil && fullDetailAgentID == nil && !showConnections && !showCreateAgentModal && !showCreateProjectModal)

            // Create Project conversational builder modal
            if showCreateProjectModal {
                V2CreateProjectModalOverlay(
                    projectsStore: projectsStore,
                    availableAgents: agentsModel.entries.map(\.displayName),
                    onDismiss: {
                        withAnimation(V2Theme.snappy) {
                            showCreateProjectModal = false
                        }
                    },
                    onCreated: { created in
                        withAnimation(V2Theme.snappy) {
                            showCreateProjectModal = false
                            selectedProjectID = created.id
                            selectedProjectGoalID = nil
                            expandedProjectIDs.insert(created.id)
                            workspace = .projects
                        }
                        showBoardToast("Created project: \(created.name) (\(created.autonomyLevel.rawValue))")
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(13)
            }

            // Create Agent conversational builder modal
            if showCreateAgentModal {
                V2CreateAgentModalOverlay(
                    existingAgentNames: agentsModel.entries.map(\.displayName),
                    onCreated: { newID, newName in
                        withAnimation(V2Theme.snappy) {
                            showCreateAgentModal = false
                            selectedAgentID = newID
                            selectedAgentTaskID = nil
                        }
                        agentsModel.reload()
                        showBoardToast("Created agent: \(newName)")
                    },
                    onClose: {
                        withAnimation(V2Theme.snappy) {
                            showCreateAgentModal = false
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(13)
            }

            // Full centered agent profile overlay (opened via double-clicking an agent card/row)
            if workspace == .agents, fullDetailAgentID != nil {
                V2AgentDetailOverlay(
                    entries: filteredAgents.isEmpty ? agentsModel.entries : filteredAgents,
                    currentAgentID: Binding(
                        get: { fullDetailAgentID ?? "" },
                        set: { newID in
                            fullDetailAgentID = newID.isEmpty ? nil : newID
                            selectedAgentID = newID.isEmpty ? nil : newID
                        }
                    ),
                    initialEditWithChat: startEditingAgentWithChat,
                    onReloadAgents: {
                        agentsModel.reload()
                    },
                    onClose: {
                        withAnimation(V2Theme.snappy) {
                            fullDetailAgentID = nil
                            startEditingAgentWithChat = false
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(10)
            }

            // Full task detail overlay centered across the entire window (sidebar + board + pane)
            if fullDetailItemID != nil {
                V2DetailOverlay(
                    items: visualItems,
                    currentItemID: Binding(
                        get: { fullDetailItemID ?? "" },
                        set: { newID in
                            fullDetailItemID = newID.isEmpty ? nil : newID
                            selectedItemID = newID.isEmpty ? nil : newID
                        }
                    ),
                    navDirection: $overlayNavDirection,
                    model: model,
                    priorities: priorities,
                    isExternalModalPresented: showConnections || showChiefPanel,
                    onMarkDone: { target in
                        _ = markDone(target, visualItems: visualItems)
                    },
                    onArchive: { target in
                        _ = archiveTask(target, visualItems: visualItems)
                    },
                    onClose: {
                        withAnimation(V2Theme.snappy) {
                            fullDetailItemID = nil
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(10)
            }

            // Centered Settings modal (Theme, AI Usage, Connections, Agents & Sync)
            if showConnections {
                V2SettingsModalOverlay(
                    model: model,
                    initialTab: settingsInitialTab,
                    initialSection: connectionsInitialSection
                ) {
                    withAnimation(V2Theme.snappy) {
                        showConnections = false
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(12)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let createdTaskToast {
                    createdTaskToastPill(createdTaskToast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let boardToastMessage {
                    boardToastPill(boardToastMessage)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 18)
            .zIndex(20)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let liveAlert = model.notificationCenter.latestLiveAlert {
                    V2LiveAlertToastPill(
                        notification: liveAlert,
                        onOpen: {
                            handleOpenNotification(liveAlert)
                        },
                        onDismiss: {
                            withAnimation(V2Theme.snappy) {
                                model.notificationCenter.dismissLiveAlert()
                            }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let undoDoneToast {
                    undoDoneToastPill(undoDoneToast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 22)
            .zIndex(30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(V2Theme.windowBackground)
        .onChange(of: searchInput) { _, next in
            searchDebounceTask?.cancel()
            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                debouncedQuery = ""
                return
            }
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                debouncedQuery = next
            }
        }
        .task {
            agentsModel.loadIfNeeded()
            learningStore.loadIfNeeded()
            projectsStore.reloadIfNeeded(force: true)
            if selectedProjectID == nil, let first = projectsStore.projects.first {
                selectedProjectID = first.id
                expandedProjectIDs.insert(first.id)
            }
            model.liveSessions.onMacBookActionCompleted = { msg in
                showBoardToast(msg)
            }
            model.startLiveBrainHostPolling()
            while !Task.isCancelled {
                await model.refreshAsync()
                projectsStore.reloadIfNeeded()
                let delay: Double = (NSApp.isActive && !NSApp.isHidden) ? 5.0 : 30.0
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
        }
        .onChange(of: workspace) { _, next in
            if next == .projects {
                agentsModel.loadIfNeeded()
                projectsStore.reloadIfNeeded(force: true)
                if selectedProjectID == nil, let first = projectsStore.projects.first {
                    selectedProjectID = first.id
                    expandedProjectIDs.insert(first.id)
                }
            } else if next == .agents {
                agentsModel.loadIfNeeded()
                ensureDefaultAgentSelectionAndExpansion(priorities: priorities)
            } else if next == .learning {
                Task { await learningStore.refresh() }
            }
        }
        .onChange(of: agentsModel.loaded) { _, isLoaded in
            if isLoaded && workspace == .agents {
                ensureDefaultAgentSelectionAndExpansion(priorities: priorities)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
            model.liveSessions.triggerImmediatePoll()
            projectsStore.reloadIfNeeded()
            if workspace == .agents {
                agentsModel.reload()
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("dev.taskboard.taskCreated"))) { note in
            let info = note.userInfo ?? [:]
            let title = (info["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pageID = (info["pageID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let taskID = (info["taskID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let assigned = (info["assigned"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            let toast = V2CreatedTaskToast(
                pageID: (pageID?.isEmpty == false ? pageID : nil),
                taskID: (taskID?.isEmpty == false ? taskID : nil),
                title: title,
                assignedLabel: (assigned?.isEmpty == false ? assigned : nil)
            )
            showCreatedTaskToast(toast)
            Task { @MainActor in
                await model.refreshAsync()
                let found = (toast.taskID.flatMap { findTask(matching: $0) })
                    ?? (toast.pageID.flatMap { findTask(matchingNotionPageID: $0) })
                if found == nil {
                    model.syncNow()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2RequestManualNotionSync)) { _ in
            model.syncNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2ShowSettings)) { _ in
            connectionsInitialSection = nil
            settingsInitialTab = .connections
            withAnimation(V2Theme.snappy) {
                showConnections = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2ShowConnections)) { _ in
            connectionsInitialSection = nil
            settingsInitialTab = .connections
            withAnimation(V2Theme.snappy) {
                showConnections = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2ShowConnectionsSlack)) { _ in
            connectionsInitialSection = .slack
            settingsInitialTab = .connections
            withAnimation(V2Theme.snappy) {
                showConnections = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .v2ShowChief)) { note in
            let pageID = note.userInfo?[V2ChiefNotificationKey.pageID] as? String
            let rawTitle = (note.userInfo?[V2ChiefNotificationKey.title] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !rawTitle.isEmpty || (pageID?.isEmpty == false) {
                chiefContext = V2ChiefContext(
                    pageID: pageID,
                    title: rawTitle.isEmpty ? "Task" : rawTitle
                )
            } else {
                chiefContext = nil
            }
            showChiefPanel = true
        }
        .sheet(isPresented: $showChiefPanel) {
            V2ChiefPanelView(
                model: model,
                context: chiefContext,
                onOpenCard: { pageID, url in
                    handleOpenChiefCard(pageID: pageID, url: url)
                },
                onClose: {
                    showChiefPanel = false
                }
            )
        }
        .onOpenURL { url in
            deepLinkRouter.handle(url: url)
        }
        .onChange(of: deepLinkRouter.pendingNonce) {
            resolvePendingDeepLink()
        }
        .onChange(of: model.loaded) {
            if model.loaded {
                V2Perf.shared.markFirstBoardRenderIfNeeded()
                V2CardChatStore.shared.resumePendingTurns(model: model)
                resolvePendingDeepLink()
            }
        }
        .onAppear {
            V2Perf.shared.markFirstBoardRenderIfNeeded()
            installBoardKeyMonitor()
            resolvePendingDeepLink()
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    // MARK: - Header (Aligned 64pt Midnight Top Bar + TaskBoard Brain Controls)

    private func mainHeader(count: Int, hasSelection: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                if !sidebarVisible {
                    HStack(spacing: 4) {
                        V2TopBarIconButton(
                            systemImage: "sidebar.left",
                            size: 28,
                            iconSize: 13,
                            helpText: "Show sidebar"
                        ) {
                            withAnimation(V2Theme.snappy) {
                                sidebarVisible = true
                            }
                        }
                        .accessibilityLabel("Show sidebar")

                        V2TopBarIconButton(
                            systemImage: "gearshape",
                            size: 28,
                            iconSize: 13,
                            helpText: "Settings (⌘,)"
                        ) {
                            connectionsInitialSection = nil
                            settingsInitialTab = .connections
                            withAnimation(V2Theme.snappy) {
                                showConnections = true
                            }
                        }
                        .accessibilityLabel("Settings")
                    }
                    .padding(.trailing, 2)
                    .transition(.opacity)
                }

                if let status = viewSelection.selectedStatus {
                    V2StatusDot(color: V2Theme.statusColor(status), size: 8)
                } else if viewSelection == .revisionRequested {
                    V2StatusDot(color: V2Theme.revisionOrange, size: 8)
                } else if viewSelection == .archive {
                    Image(systemName: "archivebox")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)
                }

                Text(viewSelection.title)
                    .font(V2Theme.titleLarge)
                    .tracking(-0.25)
                    .foregroundStyle(V2Theme.textPrimary)

                Text("\(count)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }

            if !facets.isEmpty {
                V2StyledChip(
                    text: "\(facets.activeCount) filter\(facets.activeCount == 1 ? "" : "s")",
                    tint: V2Theme.focusBlue,
                    style: .outline
                )
            }

            Spacer(minLength: 8)

            if !model.liveSessions.brainReachable {
                Button {
                    showBoardToast("Healing Brain host connection...")
                    Task {
                        let report = await model.liveSessions.healAndProbeNow()
                        if report.reachable {
                            showBoardToast("Brain host connected (\(report.latencyMs) ms via \(report.routeUsed))")
                        } else {
                            showBoardToast("Still unreachable: \(report.detail)")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(V2Theme.revisionOrange)
                            .frame(width: 6, height: 6)
                        Text("Brain host offline")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.revisionOrange)
                    }
                    .frame(height: 30)
                    .padding(.horizontal, 9)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
                            .strokeBorder(V2Theme.revisionOrange.opacity(0.36), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Flushes stale SSH sockets and reconnects to Brain host across Tailscale routes.")
            }

            // Minimalist sort control
            globalSortControl

            V2SecondaryButton(
                title: "Chief",
                systemImage: "sparkles",
                compact: true
            ) {
                chiefContext = nil
                showChiefPanel = true
            }
            .help("Ask Chief of Staff (⌘K)")

            V2NotificationBellButton(
                store: model.notificationCenter,
                onSelectNotification: { note in
                    handleOpenNotification(note)
                },
                onRetryNotification: { note in
                    handleRetryNotification(note)
                }
            )

            // Board | List segmented control
            segmentedPresentationPicker

            if hasSelection {
                V2TopBarIconButton(
                    systemImage: "sidebar.right",
                    size: 30,
                    iconSize: 13.5,
                    active: showRightPane,
                    helpText: showRightPane ? "Hide details" : "Show details"
                ) {
                    withAnimation(V2Theme.snappy) {
                        showRightPane.toggle()
                    }
                }
            }
        }
        .padding(.top, 26)
        .padding(.bottom, 8)
        .padding(.leading, sidebarVisible ? 16 : 12)
        .padding(.trailing, 18)
        .frame(height: V2Theme.topBarHeight)
        .background(V2Theme.windowBackground)
    }

    private var globalSortControl: some View {
        let current = globalSort
        let hasOverrides = !columnSorts.isEmpty
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        return HStack(spacing: 0) {
            Button {
                showGlobalSortPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                    Text(current.field.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                    if hasOverrides {
                        Circle()
                            .fill(V2Theme.focusBlue)
                            .frame(width: 5, height: 5)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .padding(.leading, 9)
                .padding(.trailing, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Sort all columns by Priority, Date added, or Due date")
            .popover(isPresented: $showGlobalSortPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SORT BY")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 2)

                    ForEach(V2SortField.allCases, id: \.self) { field in
                        let selected = current.field == field
                        Button {
                            withAnimation(V2Theme.snappy) {
                                let nextDir: V2SortDirection = (field == .dueDate && current.field != .dueDate)
                                    ? .ascending
                                    : (field != .dueDate && current.field == .dueDate ? .descending : current.direction)
                                globalSort = V2ColumnSort(field: field, direction: nextDir)
                            }
                            showGlobalSortPopover = false
                        } label: {
                            HStack(spacing: 8) {
                                Text(field.label)
                                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? V2Theme.textPrimary : V2Theme.textSecondary)
                                Spacer(minLength: 8)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.focusBlue)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 4)

                    Text("ORDER")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                    ForEach(V2SortDirection.allCases, id: \.self) { dir in
                        let selected = current.direction == dir
                        Button {
                            withAnimation(V2Theme.snappy) {
                                globalSort = V2ColumnSort(field: current.field, direction: dir)
                            }
                            showGlobalSortPopover = false
                        } label: {
                            HStack(spacing: 8) {
                                Text("\(dir.label) (\(current.field.directionHint(dir)))")
                                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? V2Theme.textPrimary : V2Theme.textSecondary)
                                Spacer(minLength: 8)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.focusBlue)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if hasOverrides {
                        Rectangle().fill(V2Theme.border).frame(height: 1).padding(.vertical, 4)
                        Button {
                            withAnimation(V2Theme.snappy) {
                                clearColumnSortOverrides()
                            }
                            showGlobalSortPopover = false
                        } label: {
                            Text("Reset per-column sort overrides")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(V2Theme.focusBlue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
                .frame(width: 230)
                .background(V2Theme.surface)
            }

            Rectangle()
                .fill(V2Theme.border)
                .frame(width: 1, height: 14)

            Button {
                withAnimation(V2Theme.snappy) {
                    globalSort = V2ColumnSort(field: current.field, direction: current.direction.toggled)
                }
            } label: {
                Image(systemName: current.direction.systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
                    .frame(width: 28, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(current.helpText), click to flip order")
        }
        .background(V2Theme.surface, in: shape)
        .overlay(shape.strokeBorder(showGlobalSortPopover ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
    }

    private func columnSortMenu(for status: TodoStatus) -> some View {
        let overrideSort = columnSorts[status]
        let effective = overrideSort ?? globalSort
        let isCustom = overrideSort != nil

        return Menu {
            Section("Sort \(V2Theme.statusShortLabel(status))") {
                ForEach(V2SortField.allCases, id: \.self) { field in
                    Button {
                        withAnimation(V2Theme.snappy) {
                            let nextDir: V2SortDirection = (field == .dueDate && effective.field != .dueDate)
                                ? .ascending
                                : (field != .dueDate && effective.field == .dueDate ? .descending : effective.direction)
                            setColumnSort(V2ColumnSort(field: field, direction: nextDir), for: status)
                        }
                    } label: {
                        HStack {
                            Text(field.label)
                            if effective.field == field {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                withAnimation(V2Theme.snappy) {
                    setColumnSort(V2ColumnSort(field: effective.field, direction: .ascending), for: status)
                }
            } label: {
                HStack {
                    Text("Ascending (\(effective.field.directionHint(.ascending)))")
                    if effective.direction == .ascending {
                        Image(systemName: "checkmark")
                    }
                }
            }

            Button {
                withAnimation(V2Theme.snappy) {
                    setColumnSort(V2ColumnSort(field: effective.field, direction: .descending), for: status)
                }
            } label: {
                HStack {
                    Text("Descending (\(effective.field.directionHint(.descending)))")
                    if effective.direction == .descending {
                        Image(systemName: "checkmark")
                    }
                }
            }

            if isCustom {
                Divider()
                Button("Use board default (\(globalSort.summaryLabel))") {
                    withAnimation(V2Theme.snappy) {
                        setColumnSort(nil, for: status)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                if isCustom {
                    Text(effective.summaryLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                } else {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
            .padding(.horizontal, isCustom ? 7 : 5.5)
            .padding(.vertical, 3)
            .background(
                isCustom ? V2Theme.focusBlue.opacity(0.13) : V2Theme.surface,
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isCustom ? V2Theme.focusBlue.opacity(0.32) : V2Theme.borderSubtle,
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sort \(V2Theme.statusShortLabel(status)): \(effective.helpText)")
    }

    private var segmentedPresentationPicker: some View {
        let trackShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius + 1, style: .continuous)
        let itemShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius - 1, style: .continuous)

        return HStack(spacing: 2) {
            ForEach(V2Presentation.allCases, id: \.self) { option in
                let active = presentation == option
                Button {
                    withAnimation(V2Theme.snappy) {
                        presentation = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option == .board ? "rectangle.split.3x1" : "list.bullet")
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                        Text(option.label)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(active ? V2Theme.surface : Color.clear, in: itemShape)
                    .shadow(color: active ? V2Theme.cardShadow : .clear, radius: 2, y: 1)
                    .contentShape(itemShape)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(V2Theme.surfaceRaised, in: trackShape)
    }

    // MARK: - Agents Header & States

    private func agentsHeader(count: Int, hasSelection: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                if !sidebarVisible {
                    HStack(spacing: 4) {
                        V2TopBarIconButton(
                            systemImage: "sidebar.left",
                            size: 28,
                            iconSize: 13,
                            helpText: "Show sidebar"
                        ) {
                            withAnimation(V2Theme.snappy) {
                                sidebarVisible = true
                            }
                        }
                        .accessibilityLabel("Show sidebar")

                        V2TopBarIconButton(
                            systemImage: "gearshape",
                            size: 28,
                            iconSize: 13,
                            helpText: "Settings (⌘,)"
                        ) {
                            connectionsInitialSection = nil
                            settingsInitialTab = .connections
                            withAnimation(V2Theme.snappy) {
                                showConnections = true
                            }
                        }
                        .accessibilityLabel("Settings")
                    }
                    .padding(.trailing, 2)
                    .transition(.opacity)
                }

                if let platform = agentFacets.platform {
                    V2SourceIconView(SourceIcon(source: platform), size: 15)
                }

                Text(agentFacets.platform.map { "\($0) agents" } ?? "All agents")
                    .font(V2Theme.titleLarge)
                    .tracking(-0.25)
                    .foregroundStyle(V2Theme.textPrimary)

                Text("\(count)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }

            if agentFacets.dropdownFilterCount > 0 {
                V2StyledChip(
                    text: "\(agentFacets.dropdownFilterCount) filter\(agentFacets.dropdownFilterCount == 1 ? "" : "s")",
                    tint: V2Theme.focusBlue,
                    style: .outline
                )
            }

            Spacer(minLength: 8)

            agentsPresentationPicker

            if hasSelection {
                V2TopBarIconButton(
                    systemImage: "sidebar.right",
                    size: 30,
                    iconSize: 13.5,
                    active: showAgentRightPane,
                    helpText: showAgentRightPane ? "Hide agent details" : "Show agent details"
                ) {
                    withAnimation(V2Theme.snappy) {
                        showAgentRightPane.toggle()
                    }
                }
            }
        }
        .padding(.top, 26)
        .padding(.bottom, 8)
        .padding(.leading, sidebarVisible ? 16 : 12)
        .padding(.trailing, 18)
        .frame(height: V2Theme.topBarHeight)
        .background(V2Theme.windowBackground)
    }

    private var agentsPresentationPicker: some View {
        let trackShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius + 1, style: .continuous)
        let itemShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius - 1, style: .continuous)

        return HStack(spacing: 2) {
            ForEach(V2AgentsPresentation.allCases, id: \.self) { option in
                let active = agentsPresentation == option
                Button {
                    withAnimation(V2Theme.snappy) {
                        agentsPresentation = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.systemImage)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                        Text(option.label)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(active ? V2Theme.surface : Color.clear, in: itemShape)
                    .shadow(color: active ? V2Theme.cardShadow : .clear, radius: 2, y: 1)
                    .contentShape(itemShape)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(V2Theme.surfaceRaised, in: trackShape)
    }

    private var agentsLoadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(V2Theme.textSecondary)
            Text("Loading your agents…")
                .font(V2Theme.bodyMedium)
                .foregroundStyle(V2Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var agentsEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "cpu")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(V2Theme.textTertiary)
            Text(debouncedQuery.isEmpty ? "No agents match these filters" : "No agents match \"\(debouncedQuery)\"")
                .font(V2Theme.titleMedium)
                .foregroundStyle(V2Theme.textPrimary)
            Text("Try clearing your role, purpose, or search filter.")
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textTertiary)
            if !agentFacets.isEmpty || !searchInput.isEmpty {
                V2GhostButton(title: "Clear filters", systemImage: "xmark.circle") {
                    withAnimation(V2Theme.snappy) {
                        agentFacets = V2AgentFacets()
                        searchInput = ""
                        debouncedQuery = ""
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectAgent(_ entry: V2AgentEntry) {
        withAnimation(V2Theme.snappy) {
            selectedAgentID = entry.id
            showAgentRightPane = true
        }
    }

    private func openFullAgentDetail(_ entry: V2AgentEntry, startEditing: Bool = false) {
        withAnimation(V2Theme.spring) {
            selectedAgentID = entry.id
            startEditingAgentWithChat = startEditing
            fullDetailAgentID = entry.id
        }
    }

    // MARK: - Board View (Responsive Midnight Grey Lanes on Pure Canvas)

    private func boardColumnsView(
        groups: [TodoStatus: [TodoItem]],
        visualItems: [TodoItem],
        priorities: [String: TodoPriority]
    ) -> some View {
        let columns: [TodoStatus] = viewSelection.displayedColumns
        let singleColumn = columns.count == 1
        let colGap: CGFloat = 12
        let outerPad: CGFloat = 16

        return GeometryReader { geo in
            let available = max(0, geo.size.width - outerPad * 2 - colGap * CGFloat(max(0, columns.count - 1)))
            let idealWidth: CGFloat = singleColumn
                ? min(440, max(320, available))
                : min(350, max(258, floor(available / CGFloat(max(1, columns.count)))))

            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(alignment: .top, spacing: colGap) {
                    ForEach(columns, id: \.self) { status in
                        V2BoardColumn(
                            status: status,
                            items: groups[status] ?? [],
                            columnWidth: idealWidth,
                            model: model,
                            priorities: priorities,
                            density: cardDensity,
                            labelStyle: cardLabelStyle,
                            selectedItemID: selectedItemID,
                            effectiveSort: columnSorts[status] ?? globalSort,
                            isCustomSort: columnSorts[status] != nil,
                            globalSortLabel: globalSort.summaryLabel,
                            onChangeSort: { nextSort in
                                withAnimation(V2Theme.snappy) {
                                    setColumnSort(nextSort, for: status)
                                }
                            },
                            onSelect: { selectCard($0) },
                            onOpenDetail: { openFullDetail($0) },
                            onMove: { item, nextStatus in
                                if nextStatus == .done {
                                    _ = markDone(item, visualItems: visualItems)
                                } else {
                                    withAnimation(V2Theme.snappy) {
                                        _ = model.move(id: item.id, to: nextStatus)
                                    }
                                }
                            },
                            onMarkDone: { item in
                                _ = markDone(item, visualItems: visualItems)
                            },
                            onScheduleFollowUp: { item, preset in
                                let res = withAnimation(V2Theme.snappy) {
                                    model.scheduleFollowUp(item, preset: preset)
                                }
                                if res.ok {
                                    showBoardToast("Moved to Follow-ups · Reminder set for \(res.dateLabel)")
                                }
                            },
                            onDrop: { ids in
                                if status == .done, ids.count == 1,
                                   let id = ids.first,
                                   let target = model.items.first(where: { $0.id == id }),
                                   target.status != .done {
                                    return markDone(target, visualItems: visualItems)
                                }
                                return withAnimation(V2Theme.snappy) {
                                    model.acceptDrop(ids, to: status)
                                }
                            }
                        )
                    }
                }
                .padding(outerPad)
                .frame(minHeight: geo.size.height, alignment: .top)
            }
        }
    }

    // MARK: - List View (Minimalist Midnight Hairline Table)

    private func listGroupedView(
        groups: [TodoStatus: [TodoItem]],
        visualItems: [TodoItem],
        priorities: [String: TodoPriority]
    ) -> some View {
        let columns: [TodoStatus] = viewSelection.displayedColumns
        let tableShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(columns, id: \.self) { status in
                    let sectionItems = groups[status] ?? []
                    if !sectionItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                if status == .inProgress {
                                    V2PulsingDot(color: V2Theme.statusColor(status), size: 7.5)
                                } else {
                                    V2StatusDot(color: V2Theme.statusColor(status), size: 7.5)
                                }
                                Text(V2Theme.statusShortLabel(status))
                                    .font(V2Theme.titleMedium)
                                    .foregroundStyle(V2Theme.textPrimary)
                                Text("\(sectionItems.count)")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(V2Theme.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                                Spacer()
                                columnSortMenu(for: status)
                            }
                            .padding(.horizontal, 2)

                            VStack(spacing: 0) {
                                // Table header row
                                HStack(spacing: 12) {
                                    Color.clear.frame(width: 14, height: 1)
                                    Text("CLIENT")
                                        .frame(width: 132, alignment: .leading)
                                    Text("PERSON")
                                        .frame(width: 118, alignment: .leading)
                                    Text("TASK")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text("STATUS")
                                        .frame(width: 148, alignment: .leading)
                                    Text("DUE")
                                        .frame(width: 72, alignment: .leading)
                                    Color.clear.frame(width: 26, height: 1)
                                    Text("ADDED")
                                        .frame(width: 64, alignment: .trailing)
                                }
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.55)
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(V2Theme.surface)

                                LazyVStack(spacing: 0) {
                                    ForEach(sectionItems) { item in
                                        let derived = model.derivedByID[item.id]
                                        Rectangle()
                                            .fill(V2Theme.borderSubtle)
                                            .frame(height: 1)

                                        V2ListRow(
                                            item: item,
                                            kind: model.kind(for: item),
                                            effectivePriority: priorities[item.id] ?? item.priority,
                                            person: model.person(for: item),
                                            labelStyle: cardLabelStyle,
                                            pickedUpLabel: derived?.pickedUpLabel ?? V2TextHelpers.firstPickedUpLabel(item: item, record: model.records[item.id]),
                                            precomputedTitle: derived?.humanizedTitle,
                                            precomputedHasDraft: derived?.hasMessageDraft,
                                            reconcileHighlight: model.reconcileHighlight(for: item),
                                            agentSignal: model.liveSession(for: item) == nil ? model.agentSignal(for: item) : nil,
                                            hasUnreadSignal: model.hasUnreadNotification(for: item),
                                            isSelected: selectedItemID == item.id,
                                            isRevisionRequested: model.isRevisionRequested(for: item),
                                            notionURL: model.notionPageURL(for: item),
                                            onSelect: { selectCard(item) },
                                            onOpenDetail: { openFullDetail(item) },
                                            onMove: { nextStatus in
                                                if nextStatus == .done {
                                                    _ = markDone(item, visualItems: visualItems)
                                                } else {
                                                    withAnimation(V2Theme.snappy) {
                                                        _ = model.move(id: item.id, to: nextStatus)
                                                    }
                                                }
                                            },
                                            onMarkDone: {
                                                _ = markDone(item, visualItems: visualItems)
                                            },
                                            onScheduleFollowUp: { preset in
                                                let res = withAnimation(V2Theme.snappy) {
                                                    model.scheduleFollowUp(item, preset: preset)
                                                }
                                                if res.ok {
                                                    showBoardToast("Moved to Follow-ups · Reminder set for \(res.dateLabel)")
                                                }
                                            }
                                        )
                                        .transition(.asymmetric(
                                            insertion: .opacity,
                                            removal: .opacity.combined(with: .move(edge: .leading))
                                        ))
                                    }
                                }
                            }
                            .background(V2Theme.surface, in: tableShape)
                            .clipShape(tableShape)
                            .overlay(tableShape.strokeBorder(V2Theme.border, lineWidth: 1))
                            .shadow(color: V2Theme.cardShadow, radius: 2.5, y: 1)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    // MARK: - States & Helpers

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(V2Theme.dangerRed)
            Text(V2PlainText.humanize(message))
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textPrimary)
            Spacer()
            V2GhostButton(title: "Try again", compact: true) { model.refresh() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(V2Theme.surfaceRaised)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
                .tint(V2Theme.textSecondary)
            Text("Loading your tasks…")
                .font(V2Theme.bodyMedium)
                .foregroundStyle(V2Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: viewSelection == .revisionRequested ? "bubble.left.and.bubble.right" : "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(V2Theme.textTertiary)
            Text(emptyTitle)
                .font(V2Theme.titleMedium)
                .foregroundStyle(V2Theme.textPrimary)
            Text(emptySubtitle)
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textTertiary)
            if !facets.isEmpty || !searchInput.isEmpty {
                V2GhostButton(title: "Clear filters", systemImage: "xmark.circle") {
                    withAnimation(V2Theme.snappy) {
                        facets = V2Facets()
                        searchInput = ""
                        debouncedQuery = ""
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if !debouncedQuery.isEmpty { return "Nothing matches \"\(debouncedQuery)\"" }
        if viewSelection == .revisionRequested { return "No change requests waiting" }
        if !facets.isEmpty { return "No tasks match these filters" }
        return "No tasks in \(viewSelection.title)"
    }

    private var emptySubtitle: String {
        if viewSelection == .revisionRequested {
            return "Tasks where you asked an agent for changes appear here."
        }
        if viewSelection == .archive {
            return "No completed or archived tasks yet."
        }
        return "Try clearing your search or filters."
    }

    private func ensureDefaultAgentSelectionAndExpansion(priorities: [String: TodoPriority]) {
        guard !agentsModel.entries.isEmpty else { return }
        let grouped = V2AgentTaskMapper.groupTasks(
            model.sortedItems,
            agents: agentsModel.entries,
            model: model,
            priorities: priorities
        )
        let ordered = V2AgentTaskMapper.orderedAgents(agentsModel.entries, tasksByAgentID: grouped)
        guard let first = ordered.first else { return }
        if selectedAgentID == nil || !agentsModel.entries.contains(where: { $0.id == selectedAgentID }) {
            selectedAgentID = first.id
        }
        if expandedAgentIDs.isEmpty {
            let targetID = selectedAgentID ?? first.id
            if !(grouped[targetID] ?? []).isEmpty {
                expandedAgentIDs.insert(targetID)
            } else if let firstWithTasks = ordered.first(where: { !(grouped[$0.id] ?? []).isEmpty }) {
                expandedAgentIDs.insert(firstWithTasks.id)
            }
        }
    }

    private func selectCard(_ item: TodoItem) {
        model.markCardNotificationsRead(item)
        withAnimation(V2Theme.snappy) {
            selectedItemID = item.id
            showRightPane = true
        }
    }

    private func openFullDetail(_ item: TodoItem) {
        model.markCardNotificationsRead(item)
        V2Perf.shared.startDetailOpen(taskID: item.id)
        withAnimation(V2Theme.spring) {
            selectedItemID = item.id
            fullDetailItemID = item.id
        }
    }

    private func handleOpenNotification(_ note: V2BoardNotification) {
        model.notificationCenter.markRead(pageID: note.pageID)
        model.notificationCenter.dismissLiveAlert()
        let matched = note.taskID.flatMap { findTask(matching: $0) }
            ?? findTask(matchingNotionPageID: note.pageID)
        if let item = matched {
            if workspace != .tasks {
                workspace = .tasks
            }
            let effStatus = model.effectiveStatus(for: item)
            if viewSelection != .all && viewSelection != .status(effStatus) {
                viewSelection = .all
            }
            if !facets.isEmpty {
                facets = V2Facets()
            }
            if !searchInput.isEmpty {
                searchInput = ""
                debouncedQuery = ""
            }
            withAnimation(V2Theme.snappy) {
                selectedItemID = item.id
                showRightPane = true
            }
            return
        }
        model.pullSinglePageNow(pageID: note.pageID)
        showBoardToast("Syncing task from Notion...")
    }

    private func handleRetryNotification(_ note: V2BoardNotification) {
        showBoardToast("Retrying \(note.agentName) on Brain host...")
        model.notificationCenter.retryStuckAgent(pageID: note.pageID) { ok, message in
            showBoardToast(ok ? message : "Retry failed: \(message)")
        }
    }

    private func findTask(matching taskID: String) -> TodoItem? {
        if let exact = model.items.first(where: { $0.persistentID == taskID || $0.id == taskID }) {
            return exact
        }
        return model.items.first {
            $0.persistentID?.caseInsensitiveCompare(taskID) == .orderedSame
                || $0.id.caseInsensitiveCompare(taskID) == .orderedSame
        }
    }

    private func findTask(matchingNotionPageID pageID: String) -> TodoItem? {
        let normalized = pageID.replacingOccurrences(of: "-", with: "").lowercased()
        guard !normalized.isEmpty else { return nil }
        return model.items.first { item in
            guard let candidate = model.notionPageID(for: item) else { return false }
            return candidate.replacingOccurrences(of: "-", with: "").lowercased() == normalized
        }
    }

    private func handleOpenChiefCard(pageID: String?, url: String?) {
        if let pageID, let matched = findTask(matchingNotionPageID: pageID) ?? findTask(matching: pageID) {
            showChiefPanel = false
            workspace = .tasks
            V2Perf.shared.startDetailOpen(taskID: matched.id)
            withAnimation(V2Theme.spring) {
                selectedItemID = matched.id
                showRightPane = true
                fullDetailItemID = matched.id
            }
            return
        }
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawURL.isEmpty,
           let openURL = TodoItem.webURL(rawURL) {
            NSWorkspace.shared.open(openURL)
            return
        }
        if let pageID, let validID = V2ChiefService.validatePageID(pageID) {
            let compactID = validID.replacingOccurrences(of: "-", with: "")
            if let fallbackURL = URL(string: "https://www.notion.so/\(compactID)") {
                NSWorkspace.shared.open(fallbackURL)
            }
        }
    }

    private func resolvePendingDeepLink() {
        guard let targetID = deepLinkRouter.pendingTaskID else { return }
        if !model.loaded {
            model.refresh()
            return
        }

        let matched = findTask(matching: targetID) ?? findTask(matchingNotionPageID: targetID)
        if let item = matched {
            _ = deepLinkRouter.consumePendingTaskID()
            openCreatedOrLinkedTask(item)
            return
        }

        // Refresh once from SQLite in case MenuBarWidget just reconciled a newly created card.
        Task { @MainActor in
            await model.refreshAsync()
            let retried = findTask(matching: targetID) ?? findTask(matchingNotionPageID: targetID)
            _ = deepLinkRouter.consumePendingTaskID()
            guard let item = retried else {
                model.syncNow()
                showBoardToast("Syncing newly created task…")
                return
            }
            openCreatedOrLinkedTask(item)
        }
    }

    private func openCreatedOrLinkedTask(_ item: TodoItem) {
        if workspace != .tasks {
            workspace = .tasks
        }
        if viewSelection != .all && viewSelection != .status(item.status) {
            viewSelection = .all
        }
        if !facets.isEmpty {
            facets = V2Facets()
        }
        if !searchInput.isEmpty {
            searchInput = ""
            debouncedQuery = ""
        }
        V2Perf.shared.startDetailOpen(taskID: item.id)
        withAnimation(V2Theme.spring) {
            selectedItemID = item.id
            showRightPane = true
            fullDetailItemID = item.id
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showCreatedTaskToast(_ toast: V2CreatedTaskToast) {
        createdTaskToastTask?.cancel()
        withAnimation(V2Theme.snappy) {
            createdTaskToast = toast
        }
        createdTaskToastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            withAnimation(V2Theme.snappy) {
                if createdTaskToast?.id == toast.id {
                    createdTaskToast = nil
                }
            }
        }
    }

    private func createdTaskToastPill(_ toast: V2CreatedTaskToast) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(V2Theme.doneGreen)

            VStack(alignment: .leading, spacing: 1) {
                Text("1 task created: \(V2PlainText.humanize(Self.shortToastTitle(toast.title, limit: 58)))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)
                if let assigned = toast.assignedLabel, !assigned.isEmpty {
                    Text("\(assigned) · preparing draft")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                }
            }

            Button {
                createdTaskToastTask?.cancel()
                withAnimation(V2Theme.snappy) { createdTaskToast = nil }
                Task { @MainActor in
                    await model.refreshAsync()
                    if let matched = (toast.taskID.flatMap { findTask(matching: $0) })
                        ?? (toast.pageID.flatMap { findTask(matchingNotionPageID: $0) }) {
                        openCreatedOrLinkedTask(matched)
                    } else {
                        model.syncNow()
                        showBoardToast("Syncing task from Notion…")
                    }
                }
            } label: {
                Text("Open")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.primaryForeground)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(V2Theme.focusBlue, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                createdTaskToastTask?.cancel()
                withAnimation(V2Theme.snappy) { createdTaskToast = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
                    .padding(5)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(V2Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(V2Theme.doneGreen.opacity(0.45), lineWidth: 1.2))
        .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
    }

    // MARK: - Mark Done (Immediate Removal + Forward Auto-Advance + Undo Toast)

    private func nextForwardItem(afterRemoving targetID: String, in visualItems: [TodoItem]) -> (id: String, direction: V2NavDirection)? {
        let isOpen: (TodoItem) -> Bool = { $0.status != .done && $0.status != .archived }
        guard let targetIndex = visualItems.firstIndex(where: { $0.id == targetID }) else {
            if let first = visualItems.first(where: { $0.id != targetID && isOpen($0) }) {
                return (first.id, .next)
            }
            return nil
        }
        // Always advance FORWARD (to the right in the current filtered order) first.
        if targetIndex + 1 < visualItems.count {
            for candidate in visualItems[(targetIndex + 1)...] where candidate.id != targetID && isOpen(candidate) {
                return (candidate.id, .next)
            }
        }
        // Only if it was the last item, go to the previous open item.
        if targetIndex > 0 {
            for candidate in visualItems[..<targetIndex].reversed() where candidate.id != targetID && isOpen(candidate) {
                return (candidate.id, .previous)
            }
        }
        return nil
    }

    @discardableResult
    private func archiveTask(_ item: TodoItem, visualItems: [TodoItem]) -> Bool {
        guard item.status != .archived else { return false }
        let previousStatus = item.status
        let wasSelected = selectedItemID == item.id
        let wasInFullDetail = fullDetailItemID == item.id
        let nextTarget = (wasSelected || wasInFullDetail)
            ? nextForwardItem(afterRemoving: item.id, in: visualItems)
            : nil

        let ok = withAnimation(V2Theme.snappy) {
            model.archive(item)
        }
        guard ok else { return false }

        if let nextTarget {
            overlayNavDirection = nextTarget.direction
            V2Perf.shared.startDetailOpen(taskID: nextTarget.id)
        }

        withAnimation(V2Theme.snappy) {
            if wasInFullDetail {
                if let nextTarget {
                    fullDetailItemID = nextTarget.id
                    selectedItemID = nextTarget.id
                } else {
                    fullDetailItemID = nil
                    selectedItemID = nil
                }
            } else if wasSelected {
                selectedItemID = nextTarget?.id
            }
        }

        let shortTitle = Self.shortToastTitle(item.title)
        let toast = V2UndoDoneToast(
            itemID: item.id,
            shortTitle: "Archived: \(shortTitle)",
            previousStatus: previousStatus,
            wasInFullDetail: wasInFullDetail
        )
        showUndoDoneToast(toast)
        return true
    }

    @discardableResult
    private func markDone(_ item: TodoItem, visualItems: [TodoItem]) -> Bool {
        guard item.status != .done else { return false }
        let previousStatus = item.status
        let wasSelected = selectedItemID == item.id
        let wasInFullDetail = fullDetailItemID == item.id
        let nextTarget = (wasSelected || wasInFullDetail)
            ? nextForwardItem(afterRemoving: item.id, in: visualItems)
            : nil

        let ok = withAnimation(V2Theme.snappy) {
            model.finish(item)
        }
        guard ok else { return false }

        if let nextTarget {
            overlayNavDirection = nextTarget.direction
            V2Perf.shared.startDetailOpen(taskID: nextTarget.id)
        }

        withAnimation(V2Theme.snappy) {
            if wasInFullDetail {
                if let nextTarget {
                    fullDetailItemID = nextTarget.id
                    selectedItemID = nextTarget.id
                } else {
                    fullDetailItemID = nil
                    selectedItemID = nil
                }
            } else if wasSelected {
                selectedItemID = nextTarget?.id
            }
        }

        let shortTitle = Self.shortToastTitle(item.title)
        let toast = V2UndoDoneToast(
            itemID: item.id,
            shortTitle: shortTitle,
            previousStatus: previousStatus,
            wasInFullDetail: wasInFullDetail
        )
        showUndoDoneToast(toast)
        return true
    }

    private func undoMarkDone(_ toast: V2UndoDoneToast) {
        undoToastTask?.cancel()
        undoToastTask = nil
        withAnimation(V2Theme.snappy) {
            undoDoneToast = nil
        }

        let restored = withAnimation(V2Theme.snappy) {
            model.move(id: toast.itemID, to: toast.previousStatus)
        }
        guard restored else { return }

        withAnimation(V2Theme.snappy) {
            selectedItemID = toast.itemID
            showRightPane = true
            if toast.wasInFullDetail || fullDetailItemID != nil {
                overlayNavDirection = .previous
                fullDetailItemID = toast.itemID
            }
        }
    }

    private func showUndoDoneToast(_ toast: V2UndoDoneToast) {
        undoToastTask?.cancel()
        withAnimation(V2Theme.snappy) {
            undoDoneToast = toast
        }
        undoToastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(V2Theme.snappy) {
                if undoDoneToast?.id == toast.id {
                    undoDoneToast = nil
                }
            }
        }
    }

    private static func shortToastTitle(_ title: String, limit: Int = 42) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: max(0, limit - 3))
        return String(trimmed[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private func undoDoneToastPill(_ toast: V2UndoDoneToast) -> some View {
        let isArchivedToast = toast.shortTitle.hasPrefix("Archived: ")
        let labelText = isArchivedToast
            ? "📦 \(V2PlainText.humanize(toast.shortTitle))"
            : "✅ Done: \(V2PlainText.humanize(toast.shortTitle))"
        return HStack(spacing: 10) {
            Image(systemName: isArchivedToast ? "archivebox.fill" : "checkmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(isArchivedToast ? V2Theme.textSecondary : V2Theme.doneGreen)

            Text(labelText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .lineLimit(1)

            Button {
                undoMarkDone(toast)
            } label: {
                Text("Undo")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.36), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(V2Theme.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
    }

    private func boardToastPill(_ text: String) -> some View {
        Text(V2PlainText.humanize(text))
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(V2Theme.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(V2Theme.surfaceRaised, in: Capsule())
            .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
            .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
    }

    private func showBoardToast(_ text: String) {
        withAnimation(V2Theme.snappy) {
            boardToastMessage = text
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            withAnimation(V2Theme.snappy) {
                if boardToastMessage == text {
                    boardToastMessage = nil
                }
            }
        }
    }

    /// Enter opens the selected task in full detail view; Cmd+D marks selected task done and advances forward.
    private func installBoardKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let targetWindow = event.window ?? NSApp.keyWindow
            guard fullDetailItemID == nil,
                  fullDetailAgentID == nil,
                  !showConnections,
                  !showChiefPanel,
                  targetWindow?.isSheet != true,
                  targetWindow?.attachedSheet == nil,
                  !V2SwipeNavigator.isEditableTextInputFocused(in: targetWindow) else {
                return event
            }

            if workspace == .agents {
                let isReturn = event.keyCode == 36 || event.keyCode == 76
                if isReturn && modifiers.isEmpty, let selectedAgentID {
                    withAnimation(V2Theme.spring) {
                        fullDetailAgentID = selectedAgentID
                    }
                    return nil
                }
                // Escape closes the agent detail inspector pane
                if event.keyCode == 53 && modifiers.isEmpty && showAgentRightPane && selectedAgentID != nil {
                    withAnimation(V2Theme.snappy) {
                        showAgentRightPane = false
                    }
                    return nil
                }
                return event
            }

            guard let selectedItemID else {
                return event
            }

            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if isReturn && modifiers.isEmpty {
                V2Perf.shared.startDetailOpen(taskID: selectedItemID)
                withAnimation(V2Theme.spring) {
                    fullDetailItemID = selectedItemID
                }
                return nil
            }

            if modifiers == .command && event.charactersIgnoringModifiers?.lowercased() == "d" {
                if let item = projection.visibleItems.first(where: { $0.id == selectedItemID })
                    ?? model.items.first(where: { $0.id == selectedItemID }),
                   item.status != .done {
                    _ = markDone(item, visualItems: projection.visualItems)
                    return nil
                }
            }

            return event
        }
    }
}

private struct V2BoardColumn: View {
    let status: TodoStatus
    let items: [TodoItem]
    let columnWidth: CGFloat
    let model: V2Model
    let priorities: [String: TodoPriority]
    let density: V2CardDensity
    let labelStyle: V2CardLabelStyle
    let selectedItemID: String?
    let effectiveSort: V2ColumnSort
    let isCustomSort: Bool
    let globalSortLabel: String
    let onChangeSort: (V2ColumnSort?) -> Void
    let onSelect: (TodoItem) -> Void
    let onOpenDetail: (TodoItem) -> Void
    let onMove: (TodoItem, TodoStatus) -> Void
    let onMarkDone: (TodoItem) -> Void
    let onScheduleFollowUp: (TodoItem, V2FollowUpPreset) -> Void
    let onDrop: ([String]) -> Bool

    @State private var dropTargeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.columnRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            // Minimalist Midnight column header (status dot + title + quiet sort + pill count)
            HStack(spacing: 7) {
                if status == .inProgress && !items.isEmpty {
                    V2PulsingDot(color: V2Theme.statusColor(status), size: 7.5)
                } else {
                    V2StatusDot(color: V2Theme.statusColor(status), size: 7.5)
                }
                Text(V2Theme.statusShortLabel(status))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Menu {
                    Section("Sort \(V2Theme.statusShortLabel(status)) by") {
                        ForEach(V2SortField.allCases, id: \.self) { field in
                            Button {
                                let nextDir: V2SortDirection = (field == .dueDate && effectiveSort.field != .dueDate)
                                    ? .ascending
                                    : (field != .dueDate && effectiveSort.field == .dueDate ? .descending : effectiveSort.direction)
                                onChangeSort(V2ColumnSort(field: field, direction: nextDir))
                            } label: {
                                HStack {
                                    Text(field.label)
                                    if effectiveSort.field == field {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        onChangeSort(V2ColumnSort(field: effectiveSort.field, direction: .ascending))
                    } label: {
                        HStack {
                            Text("Ascending (\(effectiveSort.field.directionHint(.ascending)))")
                            if effectiveSort.direction == .ascending {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    Button {
                        onChangeSort(V2ColumnSort(field: effectiveSort.field, direction: .descending))
                    } label: {
                        HStack {
                            Text("Descending (\(effectiveSort.field.directionHint(.descending)))")
                            if effectiveSort.direction == .descending {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if isCustomSort {
                        Divider()
                        Button("Use board default (\(globalSortLabel))") {
                            onChangeSort(nil)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        if isCustomSort {
                            Text(effectiveSort.summaryLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                        } else {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, isCustomSort ? 7 : 5)
                    .padding(.vertical, 3)
                    .background(
                        isCustomSort ? V2Theme.focusBlue.opacity(0.12) : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Sort \(V2Theme.statusShortLabel(status)): \(effectiveSort.helpText)")

                Text("\(items.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 10)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    if items.isEmpty {
                        Text(
                            status == .inProgress ? "No agents running"
                                : (status == .agentReview ? "Completed agent work appears here"
                                : (status == .waiting ? "Waiting on replies"
                                : (status == .backlog ? "Park low-urgency tasks here" : "Drag tasks here")))
                        )
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 22)
                            .background(
                                RoundedRectangle(cornerRadius: V2Theme.cardRadius, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                    .foregroundStyle(V2Theme.borderStrong)
                            )
                    } else {
                        ForEach(items) { item in
                            let derived = model.derivedByID[item.id]
                            V2Card(
                                item: item,
                                kind: model.kind(for: item),
                                effectivePriority: priorities[item.id] ?? item.priority,
                                person: model.person(for: item),
                                density: density,
                                labelStyle: labelStyle,
                                pickedUpLabel: derived?.pickedUpLabel ?? V2TextHelpers.firstPickedUpLabel(item: item, record: model.records[item.id]),
                                precomputedTitle: derived?.humanizedTitle,
                                precomputedHasDraft: derived?.hasMessageDraft,
                                precomputedAssignedAgent: derived?.assignedAgent,
                                precomputedAssignedEngine: derived?.assignedEngine,
                                precomputedProposalPreview: derived?.proposalPreview,
                                precomputedIsProactive: derived?.isProactiveProposal ?? false,
                                hasPrecomputedAssignment: derived != nil,
                                liveSession: model.liveSession(for: item),
                                reviewItem: model.reviewItem(for: item),
                                deliverables: model.deliverables(for: item),
                                reconcileHighlight: model.reconcileHighlight(for: item),
                                agentSignal: model.agentSignal(for: item),
                                hasUnreadSignal: model.hasUnreadNotification(for: item),
                                isSelected: selectedItemID == item.id,
                                isRevisionRequested: model.isRevisionRequested(for: item),
                                notionURL: model.notionPageURL(for: item),
                                onSelect: { onSelect(item) },
                                onOpenDetail: { onOpenDetail(item) },
                                onMove: { onMove(item, $0) },
                                onMarkDone: { onMarkDone(item) },
                                onScheduleFollowUp: { onScheduleFollowUp(item, $0) }
                            )
                            .transition(.asymmetric(
                                insertion: .opacity,
                                removal: .opacity.combined(with: .move(edge: .leading))
                            ))
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: columnWidth)
        .frame(maxHeight: .infinity)
        .background(
            dropTargeted ? V2Theme.focusBlue.opacity(0.08) : V2Theme.columnBackground,
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                dropTargeted ? V2Theme.focusBlue : Color.clear,
                lineWidth: dropTargeted ? 1.5 : 0
            )
            .allowsHitTesting(false)
        )
        .contentShape(shape)
        .dropDestination(for: String.self) { droppedIDs, _ in
            onDrop(droppedIDs)
        } isTargeted: { targeted in
            withAnimation(V2Theme.snappy) {
                dropTargeted = targeted
            }
        }
    }
}
#endif
