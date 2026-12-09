import Foundation
import XCTest
@testable import Shared

final class TaskPriorityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_014_400)
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    func testEveryScoreContributionAndAgeCap() {
        var item = TodoItem(title: "Publish", due: now.addingTimeInterval(-172_800), priority: .high)
        item.kind = .alert
        item.createdAt = now.addingTimeInterval(-30 * 86_400)
        item.proposedAction = "To: Sam\nSubject: Review\n\nReady for approval."
        let rank = TaskPriority(item: item, now: now, calendar: calendar)
        XCTAssertEqual(rank.score, 300 + 250 + 80 + 30 + 70 + 42)
        XCTAssertTrue(rank.why.hasPrefix("Overdue 2d · High"))
        item.createdAt = now.addingTimeInterval(-3 * 86_400)
        item.priority = .medium
        item.status = .inProgress
        item.kind = .followUp
        item.due = nil
        item.proposedAction = "Review the material."
        XCTAssertEqual(TaskPriority(item: item, now: now, calendar: calendar).score, 150 + 60 + 20 + 9)
        item.priority = .low
        item.status = .waiting
        item.kind = .task
        item.createdAt = now.addingTimeInterval(86_400)
        XCTAssertEqual(TaskPriority(item: item, now: now, calendar: calendar).score, 50 + 10)
    }

    func testDueBucketsAndDateOnlyDueToday() {
        var item = TodoItem(title: "Due")
        item.status = .scheduled
        for (hours, bonus) in [(-1, 250), (2, 200), (48, 120), (49, 40), (168, 40), (169, 0)] {
            item.due = now.addingTimeInterval(Double(hours) * 3600)
            XCTAssertEqual(TaskPriority(item: item, now: now, calendar: calendar).score, 100 + bonus, "\(hours) hours")
        }
        item.due = calendar.startOfDay(for: now)
        item.hasDateOnlyDue = true
        XCTAssertEqual(TaskPriority(item: item, now: now, calendar: calendar).score, 300)
    }

    func testEffectivePriorityUsesOpenRankingAndDeadlineAndDraftRules() {
        var overdue = TodoItem(title: "Overdue", due: now.addingTimeInterval(-86_400))
        overdue.status = .waiting
        let today = TodoItem(title: "Today", due: now.addingTimeInterval(3600))
        let thisWeek = TodoItem(title: "This week", due: now.addingTimeInterval(7 * 86_400))
        var draft = TodoItem(title: "Draft ready")
        draft.proposedAction = "To: Sam\nSubject: Review\n\nReady for approval."
        var waitingDraft = draft
        waitingDraft.title = "Waiting draft"
        waitingDraft.status = .waiting
        var alert = TodoItem(title: "Alert")
        alert.kind = .alert
        let explicitLow = TodoItem(title: "Explicit low", priority: .low)
        let explicitHigh = TodoItem(title: "Explicit high", priority: .high)
        var closed = today
        closed.title = "Closed"
        closed.status = .done
        var archived = explicitHigh
        archived.title = "Archived"
        archived.status = .archived
        let rest = (1...7).map { TodoItem(title: "Routine \($0)") }
        let items = [overdue, today, thisWeek, draft, waitingDraft, alert, explicitLow, explicitHigh, closed, archived] + rest

        let effective = TaskPriority.effectivePriorities(for: items, now: now, calendar: calendar)

        XCTAssertEqual(effective[overdue.id], .high)
        XCTAssertEqual(effective[today.id], .high)
        XCTAssertEqual(effective[alert.id], .high)
        XCTAssertEqual(effective[thisWeek.id], .medium)
        XCTAssertEqual(effective[draft.id], .medium)
        XCTAssertEqual(effective[waitingDraft.id], .low)
        XCTAssertEqual(effective[explicitLow.id], .low)
        XCTAssertEqual(effective[explicitHigh.id], .high)
        XCTAssertNil(effective[closed.id])
        XCTAssertEqual(effective[archived.id], .high)
        XCTAssertTrue(rest.allSatisfy { effective[$0.id] == .low })
    }

    func testScoreThenEarlierDueThenMostRecentlyUpdated() {
        let first = now.addingTimeInterval(30 * 3600)
        let later = now.addingTimeInterval(40 * 3600)
        var older = TodoItem(title: "Earlier old", due: first)
        older.updatedAt = now.addingTimeInterval(-60)
        var newer = TodoItem(title: "Earlier new", due: first)
        newer.updatedAt = now
        let latestDue = TodoItem(title: "Later", due: later)
        let explicit = TodoItem(title: "High", priority: .high)
        let sorted = TaskPriority.sorted([latestDue, older, newer, explicit], now: now, calendar: calendar)
        XCTAssertEqual(sorted.map(\.title), ["High", "Earlier new", "Earlier old", "Later"])
    }
}
