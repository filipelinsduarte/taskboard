import Foundation
import OSLog

package enum SessionSpool {
    private static let log = Logger(subsystem: "dev.taskboard.taskos", category: "SessionCapture")

    package static func root(storePath: String? = nil) -> URL {
        if let storePath, !storePath.isEmpty { return URL(fileURLWithPath: storePath).deletingLastPathComponent() }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TaskOS")
    }

    package static func enqueue(_ event: TaskSessionEvent, root: URL) throws {
        let spool = root.appendingPathComponent("session-spool", isDirectory: true)
        try TaskStore.privateDirectory(root)
        try TaskStore.privateDirectory(spool)
        let name = String(format: "%024.9f", Date().timeIntervalSince1970) + "-" + UUID().uuidString
        let pending = spool.appendingPathComponent(name + ".pending")
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw TaskStoreError.unavailable }
        defer { try? FileManager.default.removeItem(at: pending) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: JSONEncoder().encode(event))
        try handle.close()
        try FileManager.default.moveItem(at: pending, to: spool.appendingPathComponent(name + ".json"))
    }

    package static func drain(root: URL, store: TaskStore) throws {
        let spool = root.appendingPathComponent("session-spool", isDirectory: true)
        guard FileManager.default.fileExists(atPath: spool.path) else { return }
        try TaskStore.privateDirectory(spool)
        let lockURL = spool.appendingPathComponent(".lock")
        try TaskStore.checkFile(lockURL)
        let lock = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw TaskStoreError.unavailable }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw TaskStoreError.unavailable }
        let files = try FileManager.default.contentsOfDirectory(at: spool, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            try TaskStore.checkFile(file)
            do {
                let event = try JSONDecoder().decode(TaskSessionEvent.self, from: Data(contentsOf: file))
                _ = try store.capture(event)
            } catch is DecodingError {
                log.error("Discarded an invalid normalized session event")
            } catch TaskStoreError.invalid {
                log.error("Discarded an invalid normalized session event")
            }
            try FileManager.default.removeItem(at: file)
        }
    }

    package static func originalNotify(root: URL) throws -> [String]? {
        let path = root.appendingPathComponent("codex-notify-original.json")
        try TaskStore.privateDirectory(root)
        try TaskStore.checkFile(path)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try JSONDecoder().decode([String]?.self, from: Data(contentsOf: path))
    }
}
