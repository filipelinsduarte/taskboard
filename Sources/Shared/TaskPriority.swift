import Foundation

package struct TaskPriority {
    package let score: Int
    package let why: String
    private let scoreWithoutPriority: Int
    private static let dueTodayPoints = 200
    private static let dueWithinWeekPoints = 40

    package init(item: TodoItem, now: Date = Date(), calendar: Calendar = .current) {
        let due = Self.dueBonus(for: item, now: now, calendar: calendar)
        let explicit = [TodoPriority.high: 300, .medium: 150, .low: 50]
        let statuses = [TodoStatus.needsMe: 80, .agentReview: 75, .inProgress: 60, .waiting: 10]
        let kinds = [TaskKind.alert: 70, .followUp: 20]
        let priority = item.priority.flatMap { explicit[$0] } ?? 100
        let status = statuses[item.status] ?? 0
        let kind = kinds[item.kind] ?? 0
        let hasDraft = item.hasMessageDraft
        let days = item.createdAt.map { now.timeIntervalSince($0) / 86_400 } ?? 0
        let age = Int(min(max(days, 0), 14)) * 3
        scoreWithoutPriority = due.points + status + kind + (hasDraft ? 30 : 0) + age
        score = priority + scoreWithoutPriority

        let reasons = [due.label, item.priority?.rawValue.capitalized, kind > 0 ? item.kind.label : nil,
                       hasDraft ? "Draft ready" : nil, status > 0 ? item.status.label : nil]
            .compactMap { $0 }
        why = reasons.isEmpty ? "Standard priority" : reasons.prefix(3).joined(separator: " · ")
    }

    package static func sorted(_ items: [TodoItem], now: Date = Date(), calendar: Calendar = .current) -> [TodoItem] {
        sorted(items, now: now, calendar: calendar, by: \.score)
    }

    package static func effectivePriorities(for items: [TodoItem], now: Date = Date(),
                                            calendar: Calendar = .current) -> [String: TodoPriority] {
        let open = items.filter { $0.status != .done && $0.status != .archived && $0.status != .backlog }
        let ranked = sorted(open, now: now, calendar: calendar, by: \.scoreWithoutPriority)
        let highCount = max(1, Int((Double(ranked.count) * 0.20).rounded()))
        var priorities: [String: TodoPriority] = [:]
        for (index, item) in ranked.enumerated() {
            let due = dueBonus(for: item, now: now, calendar: calendar).points
            if let explicit = item.priority {
                priorities[item.id] = explicit
            } else if index < highCount || due >= dueTodayPoints {
                priorities[item.id] = .high
            } else if due >= dueWithinWeekPoints || (item.status == .needsMe && item.hasMessageDraft) {
                priorities[item.id] = .medium
            } else {
                priorities[item.id] = .low
            }
        }
        for item in items where item.status == .done || item.status == .archived || item.status == .backlog {
            priorities[item.id] = item.priority ?? (item.status == .backlog ? .low : nil)
        }
        return priorities
    }

    private static func sorted(_ items: [TodoItem], now: Date, calendar: Calendar,
                               by score: KeyPath<TaskPriority, Int>) -> [TodoItem] {
        let scored = items.map { (item: $0, score: TaskPriority(item: $0, now: now, calendar: calendar)[keyPath: score]) }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let leftDue = lhs.item.due ?? .distantFuture
            let rightDue = rhs.item.due ?? .distantFuture
            if leftDue != rightDue { return leftDue < rightDue }
            let leftUpdated = lhs.item.updatedAt ?? .distantPast
            let rightUpdated = rhs.item.updatedAt ?? .distantPast
            if leftUpdated != rightUpdated { return leftUpdated > rightUpdated }
            return lhs.item.id < rhs.item.id
        }.map(\.item)
    }

    private static func dueBonus(for item: TodoItem, now: Date, calendar: Calendar) -> (points: Int, label: String?) {
        guard let date = item.due else { return (0, nil) }
        let sameDay = calendar.isDate(date, inSameDayAs: now)
        if date < now && !(item.hasDateOnlyDue && sameDay) {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                               to: calendar.startOfDay(for: now)).day ?? 0
            return (250, days > 0 ? "Overdue \(days)d" : "Overdue")
        }
        if sameDay { return (dueTodayPoints, "Due today") }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 48 * 3600 { return (120, "Due within 48h") }
        if seconds <= 7 * 86_400 { return (dueWithinWeekPoints, "Due within 7d") }
        return (0, nil)
    }
}
