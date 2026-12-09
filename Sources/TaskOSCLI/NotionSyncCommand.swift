import Foundation
import Shared

@MainActor
enum NotionSyncCommand {
    static func run(dryRun: Bool) async throws {
        guard let token = try readToken(), !token.isEmpty else {
            throw NotionSyncError.access
        }
        let live = try TaskStore.openLive()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            if dryRun { try? FileManager.default.removeItem(at: directory) }
        }
        let store = dryRun ? try live.snapshot(to: directory.appendingPathComponent("tasks.sqlite3")) : live
        let before = Set(try store.list().compactMap(\.notionPageID))
        let sync = NotionSyncService(trace: { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        })
        defer {
            if let tasks = try? store.list() { printCounts(tasks, before: before, dryRun: dryRun) }
        }
        try await sync.sync(store: store, token: token, dryRun: dryRun)
        if !dryRun {
            try store.setState(NotionSyncState.status, NotionSyncState.successMessage(store: store))
        }
        let skipped = try store.state(NotionSyncState.skippedBodies)?.split(separator: ",").count ?? 0
        print("Unavailable Notion bodies: \(skipped)")
    }

    private static func readToken() throws -> String? {
        // The system CLI can access the login Keychain without authorizing each debug build.
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", KeychainService.service,
                             "-a", KeychainService.notionAccount, "-w"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines)
    }

    private static func printCounts(_ tasks: [TaskRecord], before: Set<String>, dryRun: Bool) {
        let imported = tasks.filter { task in
            guard let id = task.notionPageID else { return false }
            return !before.contains(id)
        }
        print("\(dryRun ? "Would import" : "Imported") \(imported.count) tasks")
        for status in TodoStatus.allCases + [.archived] {
            print("  \(status.rawValue): \(imported.filter { $0.input.status == status }.count)")
        }
    }
}
