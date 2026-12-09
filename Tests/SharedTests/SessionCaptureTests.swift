import Foundation
import XCTest
@testable import Shared

final class SessionCaptureTests: XCTestCase {
    func testClaudeEpisodesDoNotCreateTasks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("store.sqlite"))
        let command = TaskCommand(store: store)
        let args = ["session-event", "--tool", "claude", "--stdin"]
        let sequence = [
            #"{"session_id":"one","cwd":"/tmp/project","hook_event_name":"SessionStart","event_id":"1"}"#,
            #"{"session_id":"one","hook_event_name":"UserPromptSubmit","prompt":"PRIVATE","event_id":"2"}"#,
            #"{"session_id":"one","hook_event_name":"PermissionRequest","tool_use_id":"request","event_id":"3"}"#,
            #"{"session_id":"one","hook_event_name":"Notification","notification_type":"permission_prompt","event_id":"4"}"#,
            #"{"session_id":"one","hook_event_name":"Stop","event_id":"5"}"#
        ]
        for _ in 0..<2 {
            for payload in sequence { _ = try command.run(args, input: Data(payload.utf8)) }
        }
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testCodexNotifyAndRolloutsDoNotCreateTasks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("store.sqlite"))
        let command = TaskCommand(store: store)
        let notify = #"{"type":"agent-turn-complete","thread-id":"one","turn-id":"turn","cwd":"/tmp/same"}"#
        _ = try command.run(["session-event", "--tool", "codex", "--notify-argv", notify])
        let scanner = CodexRollouts(root: root, cutover: .distantPast)
        for id in ["one", "two"] {
            let url = root.appendingPathComponent("rollout-\(id).jsonl")
            let lines = """
            {"type":"session_meta","payload":{"id":"\(id)","cwd":"/tmp/same"}}
            {"type":"event_msg","payload":{"type":"task_complete","turn_id":"turn"}}
            """
            try Data(lines.utf8).write(to: url)
            try scanner.scan(store: store)
        }
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testSystemIncidentsDoNotCreateTasks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("store.sqlite"))
        try store.monitorIncident("ram", title: "RAM pressure is critical", active: true)
        try store.monitorIncident("cpu", title: "CPU usage is high", active: true)
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testMigrationPurgesSystemAlertsAndSessionTasksWhileKeepingClientWork() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("store.sqlite")
        do {
            let store = try TaskStore(url: url)
            var clientTask = TaskInput(title: "Send invoice to client")
            clientTask.origin = .brainAgent
            clientTask.client = "Acme"
            _ = try store.add(clientTask)
            var systemAlert = TaskInput(title: "RAM pressure is critical")
            systemAlert.origin = .system
            systemAlert.kind = .alert
            _ = try store.add(systemAlert)
            _ = try store.ingest(TaskSessionEvent(eventID: "s1", tool: .claude, sessionID: "sess1", cwd: "/tmp/memory", kind: .started))
            XCTAssertEqual(try store.list().count, 3)
        }
        // Reset user_version to 6 so reopening runs the v6 -> v7 purge migration.
        let downgrade = Process()
        downgrade.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        downgrade.arguments = [url.path, "PRAGMA user_version = 6;"]
        try downgrade.run()
        downgrade.waitUntilExit()
        XCTAssertEqual(downgrade.terminationStatus, 0)

        let migrated = try TaskStore(url: url)
        let remaining = try migrated.list()
        XCTAssertEqual(remaining.map(\.input.title), ["Send invoice to client"])
    }

    func testInstallerMergeAndUninstallOnCopies() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [repo.appendingPathComponent("scripts/connect-agents.py").path, "--dry-run"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["ok"] as? Bool, true)
    }
}
