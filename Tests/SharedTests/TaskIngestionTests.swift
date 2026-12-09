import Foundation
import XCTest
@testable import Shared

final class TaskIngestionTests: XCTestCase {
    func testAuthorizationValidationAndReplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        let api = TaskIngestionAPI(store: store, token: "fixture-token")
        let body = Data(#"{"title":"Follow up"}"#.utf8)
        XCTAssertEqual(api.respond(method: "POST", path: "/v1/tasks", headers: [:], body: body).status, 400)
        var headers = ["host": TaskIngestionAPI.host]
        XCTAssertEqual(api.respond(method: "POST", path: "/v1/tasks", headers: headers, body: body).status, 401)
        headers["authorization"] = "Bearer fixture-token"
        headers["idempotency-key"] = "test-replay"
        XCTAssertEqual(api.respond(method: "POST", path: "/v1/tasks", headers: headers, body: Data()).status, 400)
        let first = api.respond(method: "POST", path: "/v1/tasks", headers: headers, body: body)
        XCTAssertEqual(first.status, 201)
        XCTAssertEqual(api.respond(method: "POST", path: "/v1/tasks", headers: headers, body: body).body, first.body)
        XCTAssertEqual(api.respond(method: "POST", path: "/v1/tasks", headers: headers,
                                   body: Data(#"{"title":"Conflict"}"#.utf8)).status, 409)
        let task = try JSONDecoder().decode(TaskRecord.self, from: first.body)
        let patch = api.respond(method: "PATCH", path: "/v1/tasks/\(task.id)", headers: headers,
                                body: Data(#"{"status":"done"}"#.utf8))
        XCTAssertEqual(patch.status, 200)
        let list = api.respond(method: "GET", path: "/v1/tasks?status=done", headers: headers, body: Data())
        XCTAssertEqual(try JSONDecoder().decode([TaskRecord].self, from: list.body).map(\.id), [task.id])
    }
}
