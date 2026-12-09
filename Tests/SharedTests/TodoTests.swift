import Foundation
import XCTest
@testable import Shared

final class TodoTests: XCTestCase {
    func testLegacyFileAndLiveMutation() throws {
        let directory = fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TodoFile(home: directory)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"title":"Review","due":"2026-11-21","priority":"HIGH","url":"https://example.com","custom":42}]"#.utf8).write(to: store.url)
        let legacy = try XCTUnwrap(store.read().first)
        XCTAssertEqual(legacy.status, .needsMe)
        XCTAssertEqual(legacy.priority, .high)
        XCTAssertNotNil(legacy.due)
        XCTAssertEqual(legacy.url?.host, "example.com")

        let agentTask = TodoItem(title: "Agent task")
        _ = try store.update { $0.append(agentTask) }
        let moved = try store.update { items in
            let index = try XCTUnwrap(items.firstIndex { $0.id == legacy.id })
            items[index].status = .waiting
            items[index].updatedAt = Date()
        }
        XCTAssertEqual(moved.map(\.status), [.waiting, .needsMe])
        let reloaded = try store.read()
        XCTAssertEqual(reloaded.map(\.id), moved.map(\.id))
        XCTAssertEqual(reloaded.first?.due, legacy.due)
        XCTAssertNotNil(reloaded.first?.updatedAt)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [[String: Any]])
        XCTAssertEqual(raw.first?["custom"] as? Int, 42)
        XCTAssertEqual(raw.first?["due"] as? String, "2026-11-21")

        let savedID = try XCTUnwrap(reloaded.first?.persistentID)
        XCTAssertNotNil(UUID(uuidString: savedID))
        let remaining = try store.update { $0.removeAll { $0.id == savedID } }
        XCTAssertEqual(remaining.map(\.title), ["Agent task"])
    }

    func testNewCardWithSameTitleGetsItsOwnID() throws {
        let directory = fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TodoFile(home: directory)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"[{"title":"Review","client":"Original","custom":42}]"#.utf8).write(to: store.url)
        let items = try store.update { $0.append(TodoItem(title: "Review")) }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.client, "Original")
        XCTAssertNil(items.last?.client)
        XCTAssertNotNil(items.last?.persistentID.flatMap(UUID.init(uuidString:)))
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [[String: Any]])
        XCTAssertNil(records.last?["custom"])
    }

    func testMalformedFileIsNotOverwritten() throws {
        let directory = fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TodoFile(home: directory)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let contents = Data(#"[{"title":"Valid"},{"oops":1}]"#.utf8)
        try contents.write(to: store.url)
        XCTAssertEqual(store.readTolerant().map(\.title), ["Valid"])
        XCTAssertThrowsError(try store.update { $0.removeAll() })
        XCTAssertEqual(try Data(contentsOf: store.url), contents)
    }
    private func fixtureDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/todo-fixtures-\(UUID())")
    }
}
