import Foundation
import XCTest
@testable import Shared

final class TaskStoreTests: XCTestCase {
    func testConcurrentConnectionsAndStaleEdit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let first = try TaskStore(url: url)
        let second = try TaskStore(url: url)
        let task = try first.add(.init(title: "One"), key: "request")
        XCTAssertEqual(try second.add(.init(title: "One"), key: "request"), task)
        XCTAssertThrowsError(try second.add(.init(title: "Different"), key: "request"))
        let done = try second.patch(id: task.id, .init(status: .done, revision: task.revision))
        XCTAssertNotNil(done.completedAt)
        XCTAssertThrowsError(try first.patch(id: task.id, .init(status: .waiting, revision: task.revision)))
        XCTAssertEqual(try first.list(), [done])
    }

    func testMigrationRepairsAndReplays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let legacy = root.appendingPathComponent("legacy.json")
        let store = try TaskStore(url: url)
        try Data("[{\"title\":\"Good\"}, {}]".utf8).write(to: legacy)
        XCTAssertThrowsError(try store.importLegacy(from: legacy))
        XCTAssertTrue(try store.list().isEmpty)
        let id = UUID().uuidString
        let fixture = Data("""
        [{"id":"\(id)","title":"Good","due":"2026-11-20"},{"id":"\(id)","title":"Good"},{"title":"Good"}]
        """.utf8)
        try fixture.write(to: legacy)
        try store.importLegacy(from: legacy)
        let imported = try store.list()
        XCTAssertEqual(Set(imported.map(\.id)).count, 3)
        XCTAssertTrue(imported.contains { $0.id == id && $0.due == "2026-11-20" })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("backups"),
            includingPropertiesForKeys: nil).contains { (try? Data(contentsOf: $0)) == fixture })
        try TaskStore(url: url).importLegacy(from: legacy)
        XCTAssertEqual(try store.list(), imported)
    }

    func testEmptyMigrationAndDatabaseRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        let legacy = root.appendingPathComponent("legacy.json")
        try Data("[]".utf8).write(to: legacy)
        try store.importLegacy(from: legacy)
        try Data(#"[{"title":"Late legacy writer"}]"#.utf8).write(to: legacy)
        try store.importLegacy(from: legacy)
        XCTAssertTrue(try store.list().isEmpty)
        let task = try store.add(.init(title: "Committed to WAL"))
        let backup = try store.backup()
        let restored = try TaskStore(url: backup)
        XCTAssertEqual(try restored.list(), [task])
        XCTAssertEqual(try restored.changeRevision(), try store.changeRevision())
    }

    func testSimultaneousWritersKeepEveryTask() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("tasks.sqlite3")
        let left = try TaskStore(url: path)
        let right = try TaskStore(url: path)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<32 {
                let store = index.isMultiple(of: 2) ? left : right
                group.addTask { _ = try store.add(.init(title: "Task \(index)")) }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(try left.changeRevision(), 32)
        XCTAssertEqual(Set(try right.list().map(\.id)).count, 32)
    }

    func testCLIWorkflowAndPrivateSessionLabels() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        let cli = TaskCommand(store: store)
        let json = try cli.run(["add", "Email Y", "--kind", "follow-up", "--due", "2026-11-20", "--json"])
        let task = try JSONDecoder().decode(TaskRecord.self, from: json)
        _ = try cli.run(["done", task.id])
        let listed = try cli.run(["list", "--status", "done", "--json"])
        XCTAssertEqual(try JSONDecoder().decode([TaskRecord].self, from: listed).map(\.id), [task.id])
        let input = Data(#"{"session_id":"abc","hook_event_name":"SessionStart","cwd":"/tmp/project","prompt":"PRIVATE"}"#.utf8)
        let args = ["session-event", "--tool", "claude", "--stdin", "--json"]
        XCTAssertEqual(try cli.run(args, input: input), try cli.run(args, input: input))
        XCTAssertFalse(try cli.run(args, input: input).contains(Data("PRIVATE".utf8)))
        XCTAssertThrowsError(try cli.run(["add", "Bad", "--due", "2026-02-30"]))
    }
}
