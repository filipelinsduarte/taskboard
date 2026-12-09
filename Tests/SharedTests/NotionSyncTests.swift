import Foundation
import XCTest
@testable import Shared

@MainActor
final class NotionSyncTests: XCTestCase {
    override func setUp() {
        super.setUp()
        setenv("TASKBOARD_NOTION_SOURCE_ID", "11111111-2222-3333-4444-555555555551", 1)
        unsetenv("TASKBOARD_NOTION_DATABASE_ID")
    }

    override func tearDown() {
        unsetenv("TASKBOARD_NOTION_SOURCE_ID")
        unsetenv("TASKBOARD_NOTION_DATABASE_ID")
        super.tearDown()
    }

    func testLowercaseNotionPathsAndMissingBodiesStillImportCards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(url: directory.appendingPathComponent("tasks.sqlite3"))
        let first = "11111111-2222-3333-4444-555555555552"
        let missing = UUID().uuidString.lowercased()
        let healthy = UUID().uuidString.lowercased()
        let child = UUID().uuidString.lowercased()
        var paths: [String] = []

        func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            paths.append(url.path)
            let object: [String: Any]
            var code = 200
            switch url.path {
            case "/v1/data_sources/" + NotionSyncService.sourceID:
                let fields = NotionSchema.types.mapValues { type in
                    ["id": type, "type": type,
                     type: ["options": NotionSchema.statuses.map { ["name": $0, "id": $0] }]] as [String: Any]
                }
                object = ["properties": fields]
            case "/v1/data_sources/" + NotionSyncService.sourceID + "/query":
                let pages = [first, missing, healthy].map { id in
                    ["id": id, "last_edited_time": "2026-01-01T00:00:00Z", "properties": [
                        "Commitment": ["title": [["plain_text": id]]],
                        "Status": ["select": ["name": "To do"]]
                    ]] as [String: Any]
                }
                object = ["results": pages, "has_more": false]
            case "/v1/blocks/" + first + "/children":
                object = ["has_more": false, "results": [
                    ["type": "heading_2", "id": child, "has_children": true,
                     "heading_2": ["rich_text": [["plain_text": "Proposed action"]]]]
                ]]
            case "/v1/blocks/" + healthy + "/children":
                object = ["has_more": false, "results": [
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Proposed action: Send the reminder"]]]]
                ]]
            default:
                code = 404
                let id = url.pathComponents.dropLast().last ?? ""
                object = ["object": "error", "status": 404, "code": "object_not_found",
                          "message": "Could not find block with ID: " + id + ".",
                          "request_id": UUID().uuidString.lowercased()]
            }
            return (try JSONSerialization.data(withJSONObject: object),
                    try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)))
        }

        let sync = NotionSyncService(transport: transport, pause: { _ in })
        try await sync.sync(store: store, token: "mock-token", dryRun: true)
        let cards = try store.list()
        XCTAssertEqual(cards.count, 3)
        XCTAssertEqual(cards.first { $0.notionPageID == healthy.uppercased() }?.input.proposedAction,
                       "Send the reminder")
        XCTAssertEqual(cards.filter { $0.input.proposedAction == nil }.count, 2)
        XCTAssertTrue(paths.contains("/v1/blocks/" + child + "/children"))
        XCTAssertTrue(paths.contains("/v1/blocks/" + missing + "/children"))
        let skipped = try XCTUnwrap(store.state("notion.skipped_bodies"))
        XCTAssertEqual(Set(skipped.split(separator: ",").map(String.init)),
                       Set([first.uppercased(), missing.uppercased()]))
    }

    func testPaginationRateLimitOfflineRestartRoundTripAndReopen() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("tasks.sqlite3")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try TaskStore(url: url)
        let pageID = UUID().uuidString
        var status = "Backlog"
        var version = "2026-01-01T00:00:00Z"
        var offline = false
        var rateLimit = true
        var retries: [Double] = []
        var patches = 0
        var lostPatchResponse = false
        func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Notion-Version"), "2025-09-03")
            let url = try XCTUnwrap(request.url)
            let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil
            func response(_ object: [String: Any], code: Int = 200, headers: [String: String]? = nil) throws -> (Data, HTTPURLResponse) {
                (try JSONSerialization.data(withJSONObject: object),
                 try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)))
            }
            if url.path.hasSuffix(NotionSyncService.sourceID) {
                if rateLimit {
                    rateLimit = false
                    return try response([:], code: 429, headers: ["Retry-After": "3"])
                }
                var fields: [String: Any] = [:]
                for (name, type) in NotionSchema.types {
                    let type = name == "Status" ? "status" : type
                    let liveType = name == "Source" ? "select" : type
                    fields[name] = ["id": name, "type": liveType,
                                    liveType: ["options": (NotionSchema.statuses + ["Backlog"]).map { ["name": $0, "id": $0] }]]
                }
                return try response(["properties": fields])
            }
            if request.httpMethod == "PATCH" {
                patches += 1
                let fields = try XCTUnwrap(body?["properties"] as? [String: [String: [String: String]]])
                XCTAssertEqual(Set(fields.keys), ["Status"])
                status = try XCTUnwrap(fields["Status"]?["status"]?["id"])
                version = "2090-01-01T00:00:00Z"
                if lostPatchResponse { throw URLError(.timedOut) }
            }
            let page: [String: Any] = ["id": pageID, "last_edited_time": version, "properties": [
                "Commitment": ["title": [["plain_text": "Mock card"]]],
                "Status": ["status": ["name": status]]
            ]]
            if url.path.hasSuffix("query") {
                if body?["start_cursor"] == nil {
                    return try response(["results": [], "has_more": true, "next_cursor": "next"])
                }
                return try response(["results": [page], "has_more": false])
            }
            if url.path.hasSuffix("children") {
                return try response(["has_more": false, "results": [
                    ["type": "heading_2", "heading_2": ["rich_text": [["plain_text": "Proposed action"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Send the reminder"]]]]
                ]])
            }
            return try response(page)
        }
        let sync = NotionSyncService(transport: transport, pause: { retries.append($0) })
        try await sync.sync(store: store, token: "mock-token")
        XCTAssertTrue(retries.contains(3))
        let card = try XCTUnwrap(store.list().first)
        XCTAssertEqual(card.input.status, .backlog)
        XCTAssertEqual(card.input.origin, .brainAgent)
        XCTAssertEqual(card.input.proposedAction, "Send the reminder")
        _ = try store.patch(id: card.id, .init(status: .done))
        try await sync.sync(store: store, token: "mock-token", dryRun: true)
        XCTAssertEqual(patches, 0)
        XCTAssertEqual(try store.notionPendingCount(), 1)
        offline = true
        do {
            try await sync.sync(store: store, token: "mock-token")
            XCTFail("Offline sync should fail")
        } catch {
            XCTAssertEqual(try store.notionPendingCount(), 1)
        }

        offline = false
        let restartedStore = try TaskStore(url: url)
        let restarted = NotionSyncService(transport: transport, pause: { _ in })
        try await restarted.sync(store: restartedStore, token: "mock-token")
        XCTAssertEqual(status, "Done")
        XCTAssertEqual(patches, 1)
        XCTAssertEqual(try restartedStore.notionPendingCount(), 0)
        status = "To do"
        version = "2091-01-01T00:00:00Z"
        try await restarted.sync(store: restartedStore, token: "mock-token")
        XCTAssertEqual(try restartedStore.list().first?.input.status, .needsMe)

        _ = try restartedStore.patch(id: card.id, .init(status: .waiting))
        lostPatchResponse = true
        do {
            try await restarted.sync(store: restartedStore, token: "mock-token")
            XCTFail("The timed-out PATCH should leave its intent pending")
        } catch {
            XCTAssertEqual(try restartedStore.notionPendingCount(), 1)
        }
        version = "2092-01-01T00:00:00Z"
        try await restarted.sync(store: restartedStore, token: "mock-token")
        XCTAssertEqual(status, "Waiting on others")
        XCTAssertEqual(patches, 2, "A confirmed remote status should not be written again")
        XCTAssertEqual(try restartedStore.notionPendingCount(), 0)
    }
}

extension NotionSyncTests {
    func testApprovalRetriesLostCommentWithoutDuplicateOrLosingBadge() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        let id = UUID().uuidString.lowercased()
        var currentStatus = "To do"
        var comment = ""
        var posts = 0
        var patches = 0

        func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil
            let response: [String: Any]
            if url.path.hasSuffix(NotionSyncService.sourceID) {
                response = ["properties": NotionSchema.types.mapValues { type in
                    ["id": type, "type": type,
                     type: ["options": NotionSchema.statuses.map { ["name": $0, "id": $0] }]] as [String: Any]
                }]
            } else if url.path.hasSuffix("/children") {
                response = ["has_more": false, "results": [
                    ["type": "heading_2", "heading_2": ["rich_text": [["plain_text": "Proposed action"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Agent's take: The handoff is ready."]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Action: Ask for a review"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "To: Sam <sam@example.com>"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Subject: Handoff"]]]],
                    ["type": "paragraph", "paragraph": ["rich_text": []]],
                    ["type": "paragraph", "paragraph": ["rich_text": [["plain_text": "Please review the handoff."]]]]
                ]]
            } else if url.path.hasSuffix("/comments") {
                if request.httpMethod == "POST" {
                    posts += 1
                    let fields = try XCTUnwrap(body?["rich_text"] as? [[String: [String: String]]])
                    comment = try XCTUnwrap(fields.first?["text"]?["content"])
                    throw URLError(.timedOut)
                }
                XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                               [.init(name: "block_id", value: id)])
                let comments = comment.isEmpty ? [] : [["rich_text": [["plain_text": comment]]]]
                response = ["has_more": false, "results": comments]
            } else {
                if request.httpMethod == "PATCH" {
                    patches += 1
                    let fields = try XCTUnwrap(body?["properties"] as? [String: [String: [String: String]]])
                    currentStatus = try XCTUnwrap(fields["select"]?["select"]?["id"])
                }
                let page: [String: Any] = ["id": id, "last_edited_time": "2026-01-01T00:00:00Z", "properties": [
                    "Commitment": ["title": [["plain_text": "Mock handoff"]]],
                    "Status": ["select": ["name": currentStatus]]
                ]]
                response = url.path.hasSuffix("/query") ? ["has_more": false, "results": [page]] : page
            }
            return (try JSONSerialization.data(withJSONObject: response),
                    try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }

        let sync = NotionSyncService(transport: transport, pause: { _ in })
        try await sync.sync(store: store, token: "mock-token")
        let task = try XCTUnwrap(store.list().first)
        XCTAssertEqual(task.todo.structuredAction?.email?.body, "Please review the handoff.")
        try store.approve(id: task.id, revision: task.revision, editedBody: "Please review the handoff by Friday.")
        do {
            try await sync.sync(store: store, token: "mock-token")
            XCTFail("A lost comment response should leave the outbox pending")
        } catch NotionSyncError.temporary {}
        XCTAssertEqual(currentStatus, "In progress")
        XCTAssertEqual(try store.notionPendingCount(), 1)
        XCTAssertNil(try store.notionIntent(), "Only the acknowledged approval comment should remain")
        XCTAssertTrue(try store.list().first?.todo.isApproved == true)
        let reopened = try TaskStore(url: url)
        try await sync.sync(store: reopened, token: "mock-token")
        XCTAssertTrue(comment.hasSuffix("\n\nEdited email body:\nPlease review the handoff by Friday."))
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(patches, 1)
        XCTAssertEqual(try reopened.notionPendingCount(), 0)
        XCTAssertEqual(try reopened.list().first?.input.status, .inProgress)

        let approved = try XCTUnwrap(reopened.list().first)
        let reservation = try reopened.reserveEmail(taskID: approved.id, revision: approved.revision, body: "Sent body")
        try reopened.recordEmail(reservation, messageID: "email-mock-id", to: ["sam@example.com"])
        do {
            try await sync.sync(store: reopened, token: "mock-token")
            XCTFail("A lost email comment response should leave the comment pending")
        } catch NotionSyncError.temporary {}
        XCTAssertEqual(currentStatus, "Waiting on others")
        XCTAssertTrue(comment.hasPrefix("Sent from Task OS "))
        XCTAssertTrue(comment.hasSuffix(": email to sam@example.com, Gmail message id email-mock-id"))
        try await sync.sync(store: reopened, token: "mock-token")
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(patches, 2)
        XCTAssertEqual(try reopened.notionPendingCount(), 0)
    }
}
