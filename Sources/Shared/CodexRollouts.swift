import Foundation

package final class CodexRollouts {
    private struct Cursor {
        let inode: UInt64
        let device: UInt64
        var offset: UInt64 = 0
        var skipLine = false
        var session: String?
        var cwd: String?
        var turn: String?
        var subagent = false
        var headless: Bool?
    }

    private let root: URL
    private let cutover: Date
    private var cursors: [URL: Cursor] = [:]
    private static let chunkSize = 512 * 1024

    package init(root: URL, cutover: Date) {
        self.root = root.resolvingSymlinksInPath()
        self.cutover = cutover
    }

    package func scan(store: TaskStore) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        var recent: [(URL, Date)] = []
        for case let file as URL in entries {
            guard file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl",
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= cutover,
                  modified >= Date().addingTimeInterval(-86_400) else { continue }
            recent.append((file, modified))
        }
        let candidates = recent.sorted { $0.1 > $1.1 }.prefix(32)
        cursors = cursors.filter { entry in candidates.contains { $0.0 == entry.key } }
        for (file, _) in candidates { try read(file, store: store) }
    }

    private func read(_ file: URL, store: TaskStore) throws {
        guard file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { return }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_size >= 0 else { return }
        let inode = UInt64(info.st_ino)
        let device = UInt64(UInt32(bitPattern: info.st_dev))
        let size = UInt64(info.st_size)
        var cursor = cursors[file] ?? Cursor(inode: inode, device: device)
        if cursor.inode != inode || cursor.device != device || size < cursor.offset {
            cursor = Cursor(inode: inode, device: device)
        }
        guard !cursor.subagent, size > cursor.offset else { return }
        try handle.seek(toOffset: cursor.offset)
        guard let chunk = try handle.read(upToCount: Self.chunkSize) else { return }
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 10) {
            if !cursor.skipLine {
                try consume(Data(chunk[start..<newline]), cursor: &cursor, store: store)
            }
            cursor.skipLine = false
            cursor.offset += UInt64(newline + 1 - start)
            start = newline + 1
        }
        if start == chunk.startIndex && chunk.count == Self.chunkSize {
            cursor.skipLine = true
            cursor.offset += UInt64(chunk.count)
        }
        cursors[file] = cursor
    }

    private func consume(_ line: Data, cursor: inout Cursor, store: TaskStore) throws {
        guard let row = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = row["payload"] as? [String: Any],
              let type = row["type"] as? String else { return }
        if type == "session_meta" {
            cursor.session = payload["id"] as? String
            cursor.cwd = payload["cwd"] as? String
            let source = payload["source"] as? [String: Any]
            cursor.subagent = source?["subagent"] != nil || payload["parent_thread_id"] != nil
                || payload["source"] as? String == "subagent"
            if payload["source"] as? String == "exec" { cursor.headless = true }
            return
        }
        guard let session = cursor.session, !cursor.subagent else { return }
        if type == "turn_context" {
            cursor.turn = payload["turn_id"] as? String ?? cursor.turn
            cursor.cwd = payload["cwd"] as? String ?? cursor.cwd
            return
        }
        guard type == "event_msg", let name = payload["type"] as? String else { return }
        let kind: TaskSessionEvent.Kind
        switch name {
        case "task_started": kind = .running
        case "task_complete": kind = .finished
        case "turn_aborted": kind = .interrupted
        default: return
        }
        let date = (row["timestamp"] as? String).flatMap(Formatting.dueDate)
        guard date.map({ $0 >= cutover }) ?? (cutover == .distantPast),
              let turn = payload["turn_id"] as? String ?? cursor.turn else { return }
        cursor.turn = turn
        var event = TaskSessionEvent(eventID: TaskStore.digest(line), tool: .codex, sessionID: session,
                                     cwd: cursor.cwd, kind: kind, turnID: turn)
        event.observedAt = date
        event.headless = cursor.headless
        _ = try store.capture(event)
    }
}
