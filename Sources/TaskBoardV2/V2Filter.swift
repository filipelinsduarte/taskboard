#if os(macOS)
import Foundation
import Shared

enum V2Presentation: String, CaseIterable {
    case board
    case list

    var label: String {
        switch self {
        case .board: return "Board"
        case .list: return "List"
        }
    }
}

enum V2SortField: String, CaseIterable, Codable, Hashable, Sendable {
    case priority
    case dateAdded
    case dueDate

    var label: String {
        switch self {
        case .priority: return "Priority"
        case .dateAdded: return "Date added"
        case .dueDate: return "Due date"
        }
    }

    var shortLabel: String {
        switch self {
        case .priority: return "Priority"
        case .dateAdded: return "Date"
        case .dueDate: return "Due"
        }
    }

    var systemImage: String {
        switch self {
        case .priority: return "flag"
        case .dateAdded: return "clock"
        case .dueDate: return "calendar"
        }
    }

    func directionHint(_ direction: V2SortDirection) -> String {
        switch (self, direction) {
        case (.priority, .descending): return "High to low"
        case (.priority, .ascending): return "Low to high"
        case (.dateAdded, .descending): return "Newest first"
        case (.dateAdded, .ascending): return "Oldest first"
        case (.dueDate, .ascending): return "Soonest first"
        case (.dueDate, .descending): return "Latest first"
        }
    }
}

enum V2SortDirection: String, CaseIterable, Codable, Hashable, Sendable {
    case descending
    case ascending

    var label: String {
        switch self {
        case .descending: return "Descending"
        case .ascending: return "Ascending"
        }
    }

    var shortArrow: String {
        self == .ascending ? "↑" : "↓"
    }

    var systemImage: String {
        self == .ascending ? "arrow.up" : "arrow.down"
    }

    var toggled: V2SortDirection {
        self == .ascending ? .descending : .ascending
    }
}

struct V2ColumnSort: Codable, Equatable, Hashable, Sendable {
    var field: V2SortField = .priority
    var direction: V2SortDirection = .descending

    static let defaultSort = V2ColumnSort(field: .priority, direction: .descending)

    var summaryLabel: String {
        "\(field.shortLabel) \(direction.shortArrow)"
    }

    var helpText: String {
        "\(field.label) · \(direction.label) (\(field.directionHint(direction)))"
    }

    /// Deterministically sorts a column's items while preserving baseline rank on ties.
    func sorted(
        _ items: [TodoItem],
        records: [String: TaskRecord],
        priorities: [String: TodoPriority]
    ) -> [TodoItem] {
        guard items.count > 1 else { return items }
        if field == .priority && direction == .descending {
            // Baseline items are already in TaskPriority descending order; preserve stable priority tier grouping.
            let indexed = Array(items.enumerated())
            return indexed.sorted { lhs, rhs in
                let lp = Self.priorityTier(priorities[lhs.element.id] ?? lhs.element.priority)
                let rp = Self.priorityTier(priorities[rhs.element.id] ?? rhs.element.priority)
                if lp != rp { return lp < rp }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        let indexed = Array(items.enumerated())
        return indexed.sorted { lhs, rhs in
            switch field {
            case .priority:
                let lp = Self.priorityTier(priorities[lhs.element.id] ?? lhs.element.priority)
                let rp = Self.priorityTier(priorities[rhs.element.id] ?? rhs.element.priority)
                if lp != rp {
                    // Tier 0 = High, 1 = Medium, 2 = Low, 3 = None (missing priority always trails)
                    if lp == 3 { return false }
                    if rp == 3 { return true }
                    return direction == .descending ? (lp < rp) : (lp > rp)
                }
                // Within same priority tier, flip score order when ascending
                return direction == .descending ? (lhs.offset < rhs.offset) : (lhs.offset > rhs.offset)

            case .dateAdded:
                let ld = V2TextHelpers.firstPickedUpDate(item: lhs.element, record: records[lhs.element.id])
                let rd = V2TextHelpers.firstPickedUpDate(item: rhs.element, record: records[rhs.element.id])
                switch (ld, rd) {
                case let (a?, b?):
                    if a != b { return direction == .ascending ? (a < b) : (a > b) }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhs.offset < rhs.offset

            case .dueDate:
                let ld = lhs.element.due
                let rd = rhs.element.due
                switch (ld, rd) {
                case let (a?, b?):
                    if a != b { return direction == .ascending ? (a < b) : (a > b) }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    private static func priorityTier(_ priority: TodoPriority?) -> Int {
        switch priority {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        case nil: return 3
        }
    }
}

enum V2ViewSelection: Hashable {
    case all
    case status(TodoStatus)
    case revisionRequested
    case archive

    var title: String {
        switch self {
        case .all: return "All tasks"
        case let .status(status): return V2Theme.statusShortLabel(status)
        case .revisionRequested: return "Changes requested"
        case .archive: return "Archived"
        }
    }

    var selectedStatus: TodoStatus? {
        if case let .status(status) = self { return status }
        return nil
    }

    var displayedColumns: [TodoStatus] {
        switch self {
        case .all, .revisionRequested:
            return V2Filter.activeBoardStatuses
        case let .status(status):
            return [status]
        case .archive:
            return V2Filter.archiveStatuses
        }
    }
}

enum V2DateAddedRange: String, CaseIterable, Codable, Hashable, Sendable {
    case today
    case last7Days
    case last14Days
    case last30Days
    case thisMonth
    case lastMonth
    case olderThan30Days

    var label: String {
        switch self {
        case .today: return "Today"
        case .last7Days: return "Last 7 days"
        case .last14Days: return "Last 14 days"
        case .last30Days: return "Last 30 days"
        case .thisMonth: return "This month"
        case .lastMonth: return "Last month"
        case .olderThan30Days: return "Older than 30 days"
        }
    }

    private static var localCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    /// Precomputed half-open / inclusive date window so filtering hundreds of tasks is O(1) per card.
    struct Window: Sendable {
        let lowerBound: Date?
        let upperBoundExclusive: Date?

        func contains(_ date: Date?) -> Bool {
            guard let date else { return false }
            if let lowerBound, date < lowerBound { return false }
            if let upperBoundExclusive, date >= upperBoundExclusive { return false }
            return true
        }
    }

    func window(relativeTo now: Date = Date()) -> Window {
        let cal = Self.localCalendar
        let startOfToday = cal.startOfDay(for: now)
        switch self {
        case .today:
            return Window(lowerBound: startOfToday, upperBoundExclusive: nil)
        case .last7Days:
            let start = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return Window(lowerBound: start, upperBoundExclusive: nil)
        case .last14Days:
            let start = cal.date(byAdding: .day, value: -13, to: startOfToday) ?? startOfToday
            return Window(lowerBound: start, upperBoundExclusive: nil)
        case .last30Days:
            let start = cal.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return Window(lowerBound: start, upperBoundExclusive: nil)
        case .thisMonth:
            let comps = cal.dateComponents([.year, .month], from: now)
            let startOfMonth = cal.date(from: comps) ?? startOfToday
            let startOfNextMonth = cal.date(byAdding: .month, value: 1, to: startOfMonth)
            return Window(lowerBound: startOfMonth, upperBoundExclusive: startOfNextMonth)
        case .lastMonth:
            let comps = cal.dateComponents([.year, .month], from: now)
            let startOfThisMonth = cal.date(from: comps) ?? startOfToday
            let startOfLastMonth = cal.date(byAdding: .month, value: -1, to: startOfThisMonth) ?? startOfToday
            return Window(lowerBound: startOfLastMonth, upperBoundExclusive: startOfThisMonth)
        case .olderThan30Days:
            let cutoff = cal.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return Window(lowerBound: nil, upperBoundExclusive: cutoff)
        }
    }

    func matches(_ date: Date?, relativeTo now: Date = Date()) -> Bool {
        window(relativeTo: now).contains(date)
    }
}

struct V2Facets: Codable, Equatable {
    var origins: Set<TaskOrigin> = []
    var kinds: Set<TaskKind> = []
    var clients: Set<String> = []
    var projectIDs: Set<String> = []
    var priorities: Set<TodoPriority?> = []
    var dateAdded: V2DateAddedRange? = nil
    var draftsOnly = false

    init(
        origins: Set<TaskOrigin> = [],
        kinds: Set<TaskKind> = [],
        clients: Set<String> = [],
        projectIDs: Set<String> = [],
        priorities: Set<TodoPriority?> = [],
        dateAdded: V2DateAddedRange? = nil,
        draftsOnly: Bool = false
    ) {
        self.origins = origins
        self.kinds = kinds
        self.clients = clients
        self.projectIDs = projectIDs
        self.priorities = priorities
        self.dateAdded = dateAdded
        self.draftsOnly = draftsOnly
    }

    enum CodingKeys: String, CodingKey {
        case origins, kinds, clients, projectIDs, priorities, dateAdded, draftsOnly
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origins = try c.decodeIfPresent(Set<TaskOrigin>.self, forKey: .origins) ?? []
        kinds = try c.decodeIfPresent(Set<TaskKind>.self, forKey: .kinds) ?? []
        clients = try c.decodeIfPresent(Set<String>.self, forKey: .clients) ?? []
        projectIDs = try c.decodeIfPresent(Set<String>.self, forKey: .projectIDs) ?? []
        priorities = try c.decodeIfPresent(Set<TodoPriority?>.self, forKey: .priorities) ?? []
        dateAdded = try c.decodeIfPresent(V2DateAddedRange.self, forKey: .dateAdded)
        draftsOnly = try c.decodeIfPresent(Bool.self, forKey: .draftsOnly) ?? false
    }

    var isEmpty: Bool {
        origins.isEmpty && kinds.isEmpty && clients.isEmpty && projectIDs.isEmpty && priorities.isEmpty && dateAdded == nil && !draftsOnly
    }

    var activeCount: Int {
        origins.count + kinds.count + clients.count + projectIDs.count + priorities.count + (dateAdded != nil ? 1 : 0) + (draftsOnly ? 1 : 0)
    }
}

struct V2Filter {
    /// Active Kanban board columns (completed & archived tasks live in the sidebar's Archived view).
    static let activeBoardStatuses: [TodoStatus] = [.needsMe, .inProgress, .agentReview, .waiting, .scheduled, .backlog]
    /// Columns shown inside the sidebar's Archived view (completed first, then archived).
    static let archiveStatuses: [TodoStatus] = [.done, .archived]

    var view: V2ViewSelection = .all
    var facets = V2Facets()
    var query = ""

    /// Items matching facet filters + search query (before applying the sidebar view selection).
    /// Preserves the input ordering (which is already `TaskPriority.sorted` from `V2Model`).
    func matchingFacetItems(
        in items: [TodoItem],
        records: [String: TaskRecord],
        priorities: [String: TodoPriority],
        derivedByID: [String: V2ItemDerived] = [:],
        projectIDByTaskID: [String: String] = [:],
        now: Date = Date()
    ) -> [TodoItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasOrigins = !facets.origins.isEmpty
        let hasKinds = !facets.kinds.isEmpty
        let hasClients = !facets.clients.isEmpty
        let hasProjects = !facets.projectIDs.isEmpty
        let hasPriorities = !facets.priorities.isEmpty
        let dateWindow = facets.dateAdded?.window(relativeTo: now)
        let draftsOnly = facets.draftsOnly

        if !hasOrigins && !hasKinds && !hasClients && !hasProjects && !hasPriorities && dateWindow == nil && !draftsOnly && search.isEmpty {
            return items
        }

        let foldedSearch = search.isEmpty ? "" : V2PriorityEngine.foldForSearch(search)
        return items.filter { item in
            if hasOrigins, !facets.origins.contains(item.displayOrigin) { return false }
            if hasKinds, !facets.kinds.contains(records[item.id]?.input.kind ?? .task) { return false }
            if hasClients, !facets.clients.contains(item.client ?? "") { return false }
            if hasProjects {
                guard let pid = projectIDByTaskID[item.id], facets.projectIDs.contains(pid) else { return false }
            }
            if hasPriorities, !facets.priorities.contains(priorities[item.id]) { return false }
            if let dateWindow {
                let pickedUp = V2TextHelpers.firstPickedUpDate(item: item, record: records[item.id])
                if !dateWindow.contains(pickedUp) { return false }
            }
            if draftsOnly, !V2ActionParseCache.shared.hasMessageDraft(for: item) { return false }
            guard !foldedSearch.isEmpty else { return true }
            if let searchable = derivedByID[item.id]?.searchableText {
                return searchable.contains(foldedSearch)
            }
            return [item.title, item.client, item.source, item.notes, item.proposedAction]
                .compactMap { $0 }
                .contains { $0.localizedStandardContains(search) }
        }
    }

    func applyView(
        to prioritized: [TodoItem],
        records: [String: TaskRecord],
        isRevisionRequested: (String?) -> Bool,
        statusOf: (TodoItem) -> TodoStatus = { $0.status }
    ) -> [TodoItem] {
        switch view {
        case .all:
            return prioritized.filter { Self.activeBoardStatuses.contains(statusOf($0)) }
        case let .status(status):
            return prioritized.filter { statusOf($0) == status }
        case .revisionRequested:
            return prioritized.filter { item in
                let st = statusOf(item)
                return st != .done && st != .archived
                    && isRevisionRequested(records[item.id]?.notionPageID)
            }
        case .archive:
            return prioritized.filter {
                let st = statusOf($0)
                return st == .done || st == .archived
            }
        }
    }

    /// Flat visual order matching the displayed columns/groups (so Tinder swipe matches screen order).
    func visualOrderedItems(
        from visibleItems: [TodoItem],
        grouped precomputedGroups: [TodoStatus: [TodoItem]]? = nil,
        statusOf: (TodoItem) -> TodoStatus = { $0.status }
    ) -> [TodoItem] {
        let columns = view.displayedColumns
        let grouped = precomputedGroups ?? Dictionary(grouping: visibleItems, by: statusOf)
        var ordered: [TodoItem] = []
        ordered.reserveCapacity(visibleItems.count)
        for column in columns {
            if let list = grouped[column] {
                ordered.append(contentsOf: list)
            }
        }
        return ordered
    }
}
#endif
