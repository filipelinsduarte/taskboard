import Foundation
import XCTest
@testable import Shared

final class Phase45Tests: XCTestCase {
    #if os(macOS)
    func testTaskDeepLinkValidatesRouteAndUUID() throws {
        let id = UUID().uuidString
        func url(_ value: String) throws -> URL { try XCTUnwrap(URL(string: value)) }
        XCTAssertEqual(try TaskSessionRoute.task.id(from: url("taskos://task/\(id)")), id)
        XCTAssertNil(try TaskSessionRoute.task.id(from: url("taskos://task/\(id)/other")))
        XCTAssertNil(try TaskSessionRoute.task.id(from: url("taskos://task/invalid")))
        XCTAssertNil(try TaskSessionRoute.task.id(from: url("taskos-focus://task/\(id)")))
        XCTAssertNil(try TaskSessionRoute.task.id(from: url("taskos://task/\(id)?unexpected=1")))
    }
    #endif

    func testHeadlessCaptureDoesNotCreateTasks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        var event = TaskSessionEvent(eventID: "finish", tool: .codex, sessionID: "batch", kind: .finished)
        event.headless = true
        _ = try store.capture(event)
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testLiveAgentSessionsIncludeGemini() {
        let now = Date()
        let gemini = AgentSession(id: "42:1:0", agent: .gemini, startedAt: now, cwd: "/tmp/app", inForeground: true)
        let session = TerminalSession(id: 1, host: "iTerm", tty: "ttys001", cwd: "/tmp/app",
                                      command: "agy", isIdle: false, startedAt: now, agents: [gemini])
        let live = LiveAgentSession.terminals([session])
        XCTAssertEqual(live.count, 1)
        XCTAssertEqual(live.first?.tool, "Gemini")
    }

    func testBannerReceiptsSurviveRestartAndTitleEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        var task = TaskInput(title: "Task")
        task.due = "2026-11-20"
        let row = try store.add(task)
        let revision = try XCTUnwrap(store.bannerTasks().first?.1)
        let key = TaskBannerPolicy.activationKey(taskID: row.id, revision: revision)
        try store.recordBanner(key, taskID: row.id, at: Date())
        var edit = TaskPatch()
        edit.title = "Edited"
        edit.due = "2026-11-21"
        _ = try store.patch(id: row.id, edit)
        let reopened = try TaskStore(url: url)
        XCTAssertEqual(try reopened.bannerTasks().first?.1, revision)
        XCTAssertTrue(try reopened.bannerReceipts().contains(key))
        XCTAssertEqual(try reopened.bannerTasks().first?.0.due, "2026-11-21")
        _ = try reopened.patch(id: row.id, .init(status: .done))
        XCTAssertTrue(try reopened.bannerTasks().isEmpty)
        _ = try reopened.patch(id: row.id, .init(status: .needsMe))
        XCTAssertNotEqual(try reopened.bannerTasks().first?.1, revision)
    }

    func testRemoteStatusConflictAndEcho() {
        let local = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(NotionStatus.remoteWins(previous: "To do", current: "To do", local: local, remote: local))
        XCTAssertTrue(NotionStatus.remoteWins(previous: "To do", current: "Done", local: local, remote: local))
        XCTAssertEqual(NotionStatus.local("In progress"), .inProgress)
        XCTAssertEqual(NotionStatus.local("Backlog"), .backlog)
        XCTAssertEqual(NotionStatus.remote(.backlog), "Backlog")
        XCTAssertEqual(NotionStatus.remote(.scheduled), "To do")
    }

    func testQuietHoursAndDateOnlyDeadline() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let night = try XCTUnwrap(Formatting.dueDate("2026-11-20T22:00:00Z"))
        let morning = try XCTUnwrap(Formatting.dueDate("2026-11-20T08:00:00Z"))
        XCTAssertTrue(TaskBannerPolicy.quiet(at: night, calendar: calendar))
        XCTAssertFalse(TaskBannerPolicy.quiet(at: morning, calendar: calendar))
        XCTAssertEqual(TaskBannerPolicy.dueStart("2026-11-20", calendar: calendar), morning.addingTimeInterval(3600))
    }
}
