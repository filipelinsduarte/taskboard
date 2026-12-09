import CSQLite
import CryptoKit
import Foundation
import Darwin

package final class TaskStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.taskboard.taskos.store")
    private let db: OpaquePointer
    private let root: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private static let liveLock = NSLock()
    private static var liveStore: TaskStore?

    package static func openLive() throws -> TaskStore {
        try liveLock.withLock {
            if let liveStore { return liveStore }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let store = try TaskStore(url: home.appendingPathComponent("Library/Application Support/TaskOS/tasks.sqlite3"))
            try store.importLegacy(from: TodoFile(home: home).url)
            liveStore = store
            return store
        }
    }

    package init(url: URL, readOnly: Bool = false) throws {
        root = url.deletingLastPathComponent()
        if readOnly {
            try Self.checkFile(url)
        } else {
            try Self.privateDirectory(root)
            try Self.privateFile(url)
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            try Self.checkFile(URL(fileURLWithPath: url.path + suffix))
        }
        guard let resolved = realpath(root.path, nil) else { throw TaskStoreError.unsafeFile }
        defer { free(resolved) }
        let path = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(url.lastPathComponent).path
        var connection: OpaquePointer?
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let result = sqlite3_open_v2(path, &connection, mode | SQLITE_OPEN_NOFOLLOW, nil)
        guard result == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw TaskStoreError.unavailable
        }
        db = connection
        encoder.outputFormatting = [.sortedKeys]
        do {
            sqlite3_busy_timeout(db, 5000)
            if readOnly {
                return
            }
            // Rebuilding tasks must preserve rows in its referencing tables.
            try sql("PRAGMA foreign_keys = OFF")
            guard try sql("PRAGMA journal_mode = WAL").first?.first == "wal" else {
                throw TaskStoreError.unavailable
            }
            try transaction {
                switch try sql("PRAGMA user_version").first?.first {
                case "0":
                    try script(Self.schema)
                    try migrateEditableEmailDrafts()
                    try migratePurgeNonClientNoise()
                    try sql("PRAGMA user_version = 9")
                case "1":
                    try sql("ALTER TABLE tasks ADD COLUMN activation_revision INTEGER")
                    try sql("ALTER TABLE notion_outbox ADD COLUMN attempted INTEGER NOT NULL DEFAULT 0")
                    fallthrough
                case "2":
                    try sql("ALTER TABLE tasks ADD COLUMN approved_at TEXT")
                    try sql("ALTER TABLE notion_outbox ADD COLUMN approval_at TEXT")
                    try sql(Self.legacyApprovalCommentsSchema)
                    fallthrough
                case "3":
                    try sql("ALTER TABLE notion_outbox ADD COLUMN comment_text TEXT")
                    try sql("ALTER TABLE notion_approval_comments ADD COLUMN comment_text TEXT")
                    fallthrough
                case "4":
                    try migrateEmailSending()
                    fallthrough
                case "5":
                    try migrateEditableEmailDrafts()
                    fallthrough
                case "6":
                    try migratePurgeNonClientNoise()
                    fallthrough
                case "7":
                    try migrateAgentReviewStatus()
                    fallthrough
                case "8":
                    try migrateBacklogStatus()
                case "9": break
                default: throw TaskStoreError.unsupportedSchema
                }
            }
            try sql("PRAGMA foreign_keys = ON")
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    package func changeRevision() throws -> Int {
        try queue.sync { try revision() }
    }

    package func list(status: TodoStatus? = nil) throws -> [TaskRecord] {
        try queue.sync {
            let rows = try sql(
                "SELECT \(Self.recordJSON) FROM tasks WHERE (? IS NULL OR status = ?) ORDER BY created_at, rowid",
                [status?.rawValue, status?.rawValue]
            )
            return try rows.map { try decode(TaskRecord.self, $0[0]) }
        }
    }

    package func add(_ input: TaskInput, key: String? = nil, source: String? = nil) throws -> TaskRecord {
        let input = try input.validated()
        return try queue.sync {
            try transaction {
                try replay(scope: "add", key: key, input: input) { try insert(input, key: key, source: source) }
            }
        }
    }

    package func patch(id: String, _ patch: TaskPatch, key: String? = nil) throws -> TaskRecord {
        let id = try Self.uuid(id)
        guard patch.title != nil || patch.status != nil || patch.notes != nil || patch.due != nil ||
                patch.sourceURL != nil || patch.client != nil || patch.priority != nil else {
            throw TaskStoreError.invalid
        }
        return try queue.sync {
            try transaction {
                try replay(scope: "patch:\(id)", key: key, input: patch) {
                    let record = try find(id)
                    var input = record.input
                    input.title = patch.title ?? input.title
                    input.status = patch.status ?? input.status
                    input.notes = patch.notes ?? input.notes
                    input.due = patch.due ?? input.due
                    input.sourceURL = patch.sourceURL ?? input.sourceURL
                    input.client = patch.client ?? input.client
                    input.priority = patch.priority ?? input.priority
                    return try update(record, input: input, expected: patch.revision)
                }
            }
        }
    }

    package func replace(id: String, input: TaskInput, revision: Int, source: String?) throws -> TaskRecord {
        try queue.sync {
            try transaction {
                let record = try find(Self.uuid(id))
                var edited = record.input
                edited.title = input.title
                edited.status = input.status
                edited.notes = input.notes
                edited.client = input.client
                edited.priority = input.priority
                edited.kind = input.kind ?? edited.kind
                edited.sourceURL = input.sourceURL
                if edited.due.flatMap(Formatting.dueDate) != input.due.flatMap(Formatting.dueDate) {
                    edited.due = input.due
                }
                return try update(record, input: edited, expected: revision, legacySource: source, replacesSource: true)
            }
        }
    }

    package func delete(id: String, revision: Int) throws {
        try queue.sync {
            try transaction {
                let record = try find(Self.uuid(id))
                guard record.revision == revision else { throw TaskStoreError.conflict }
                guard record.notionPageID == nil else { throw TaskStoreError.conflict }
                if try pendingEmail(taskID: record.id, at: Date()) { throw GmailSendingError.duplicate }
                try sql("DELETE FROM tasks WHERE id = ?", [record.id])
                _ = try bump()
            }
        }
    }

    package func ingest(_ event: TaskSessionEvent) throws -> TaskRecord {
        guard !event.sessionID.isEmpty, event.sessionID.utf8.count <= 256,
              (event.turnID?.utf8.count ?? 0) <= 256, (event.cwd?.utf8.count ?? 0) <= 2048 else {
            throw TaskStoreError.invalid
        }
        return try queue.sync {
            try transaction {
                try replay(scope: "session:\(event.tool.rawValue):\(event.sessionID)", key: event.eventID, input: event) {
                    let identity = [event.tool.rawValue, event.sessionID]
                    let current = try sql("SELECT context_task_id FROM sessions WHERE tool = ? AND session_id = ?", identity)
                        .first?.first ?? nil
                    let linked = try event.taskID.map(Self.uuid)
                    let task: TaskRecord
                    if let id = linked ?? current {
                        task = try find(id)
                    } else {
                        let project = event.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
                        let label = event.tool == .claude ? "Claude Code" : "Codex"
                        var input = TaskInput(title: Formatting.title(project).map { "\(label) · \($0)" } ?? label)
                        input.origin = event.tool == .claude ? .claude : .codex
                        input.status = .waiting
                        try sql("INSERT OR IGNORE INTO sessions(tool, session_id, lifecycle_state, last_event_time) VALUES (?, ?, ?, ?)",
                                identity + [event.kind.rawValue, TaskInput.timestamp(Date())])
                        input.sessionTool = event.tool
                        input.sessionID = event.sessionID
                        task = try insert(input)
                    }
                    try sql("""
                        INSERT INTO sessions(tool, session_id, cwd, lifecycle_state, current_turn, last_event_time, context_task_id)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(tool, session_id) DO UPDATE SET cwd = coalesce(excluded.cwd, cwd),
                        lifecycle_state = excluded.lifecycle_state, current_turn = coalesce(excluded.current_turn, current_turn),
                        last_event_time = excluded.last_event_time, context_task_id = excluded.context_task_id
                        """, identity + [event.cwd, event.kind.rawValue, event.turnID, TaskInput.timestamp(Date()), task.id])
                    _ = try bump()
                    return task
                }
            }
        }
    }

    package func snapshot(to output: URL) throws -> TaskStore {
        try queue.sync {
            try Self.privateDirectory(output.deletingLastPathComponent())
            try Self.privateFile(output)
            try copyDatabase(to: output)
            return try TaskStore(url: output)
        }
    }

    package func backup() throws -> URL {
        try queue.sync {
            let backups = root.appendingPathComponent("backups", isDirectory: true)
            try Self.privateDirectory(backups)
            let name = "tasks-\(UUID().uuidString).sqlite3"
            let output = backups.appendingPathComponent(name)
            let staging = backups.appendingPathComponent(".\(name).partial")
            try Self.privateFile(staging)
            defer { try? FileManager.default.removeItem(at: staging) }
            try copyDatabase(to: staging)
            try FileManager.default.moveItem(at: staging, to: output)
            return output
        }
    }

    private func copyDatabase(to output: URL) throws {
        var destination: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        let path = output.resolvingSymlinksInPath().path
        // Foundation can shorten the system's /private aliases.
        guard let resolved = realpath(path, nil) else { throw TaskStoreError.unsafeFile }
        defer { free(resolved) }
        let result = sqlite3_open_v2(resolved, &destination, flags, nil)
        defer { sqlite3_close(destination) }
        guard result == SQLITE_OK, let destination,
              let backup = sqlite3_backup_init(destination, "main", db, "main") else {
            throw TaskStoreError.unavailable
        }
        let copied = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        guard copied == SQLITE_DONE, finished == SQLITE_OK else { throw TaskStoreError.unavailable }
    }

    package func importLegacy(from source: URL) throws {
        try queue.sync {
            try transaction {
                guard try sql("SELECT value FROM store_state WHERE key = 'legacy_import'").isEmpty else { return }
                try Self.checkFile(source, requirePrivate: false)
                let data: Data
                do { data = try Data(contentsOf: source) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
                let fingerprint = Self.digest(data)
                let backups = root.appendingPathComponent("backups", isDirectory: true)
                try Self.privateDirectory(backups)
                let backup = backups.appendingPathComponent("todos-\(fingerprint).json")
                try Self.checkFile(backup)
                if FileManager.default.fileExists(atPath: backup.path) {
                    guard try Data(contentsOf: backup) == data else { throw TaskStoreError.unsafeFile }
                } else {
                    let staging = backups.appendingPathComponent(UUID().uuidString)
                    try Self.privateFile(staging)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    let handle = try FileHandle(forWritingTo: staging)
                    defer { try? handle.close() }
                    try handle.write(contentsOf: data)
                    try handle.synchronize()
                    try FileManager.default.moveItem(at: staging, to: backup)
                }
                guard let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: backup)) as? [Any] else {
                    throw TaskStoreError.invalid
                }
                let reserved = Set(rows.compactMap { ($0 as? [String: Any])?["id"] as? String }
                    .compactMap { UUID(uuidString: $0)?.uuidString })
                var seen = Set<String>()
                for (index, value) in rows.enumerated() {
                    guard let row = value as? [String: Any] else { throw TaskStoreError.legacyRecord(index) }
                    let raw = try JSONSerialization.data(withJSONObject: row)
                    guard let todo = try? decoder.decode(TodoItem.self, from: raw) else {
                        throw TaskStoreError.legacyRecord(index)
                    }
                    var input = TaskInput(todo: todo)
                    input.due = row["due"] as? String
                    let source = todo.source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    input.origin = ["claude code": .claude, "taskboard brain": .brainAgent][source ?? ""]
                        ?? source.flatMap(TaskOrigin.init(rawValue:)) ?? .manual
                    let candidate = todo.persistentID.flatMap { UUID(uuidString: $0)?.uuidString }
                    let id: String
                    if let candidate, seen.insert(candidate).inserted {
                        id = candidate
                    } else {
                        var attempt = 0
                        var generated: String
                        repeat {
                            generated = Self.stableUUID("\(fingerprint):\(index):\(attempt)")
                            attempt += 1
                        } while reserved.contains(generated) || !seen.insert(generated).inserted
                        id = generated
                    }
                    for field in ["due", "updatedAt", "status", "priority", "notes", "client", "url", "source"] {
                        if let value = row[field], !(value is NSNull), !(value is String) {
                            throw TaskStoreError.legacyRecord(index)
                        }
                    }
                    if let status = row["status"] as? String, TodoStatus(rawValue: status) == nil {
                        throw TaskStoreError.legacyRecord(index)
                    }
                    if let priority = row["priority"] as? String, TodoPriority(rawValue: priority.lowercased()) == nil {
                        throw TaskStoreError.legacyRecord(index)
                    }
                    if row["updatedAt"] is String, todo.updatedAt == nil {
                        throw TaskStoreError.legacyRecord(index)
                    }
                    guard let validated = try? input.validated() else { throw TaskStoreError.legacyRecord(index) }
                    _ = try insert(validated, id: id, source: todo.source,
                                   timestamp: todo.updatedAt.map(TaskInput.timestamp))
                }
                try sql("INSERT INTO store_state VALUES ('legacy_import', ?)", [fingerprint])
            }
        }
    }

    private func find(_ id: String) throws -> TaskRecord {
        guard let row = try sql("SELECT \(Self.recordJSON) FROM tasks WHERE id = ?", [id]).first else {
            throw TaskStoreError.missing
        }
        return try decode(TaskRecord.self, row[0])
    }

    private func update(_ record: TaskRecord, input: TaskInput, expected: Int?,
                        legacySource: String? = nil, replacesSource: Bool = false,
                        remote: Bool = false) throws -> TaskRecord {
        guard expected == nil || expected == record.revision else { throw TaskStoreError.conflict }
        var input = try input.validated()
        input.status = input.status ?? .needsMe
        if record.notionPageID != nil, !remote {
            var remoteContent = record.input
            remoteContent.status = input.status
            guard input == remoteContent else { throw TaskStoreError.conflict }
        }
        let source = replacesSource ? legacySource : record.legacySource
        guard record.notionPageID == nil || source == record.legacySource else { throw TaskStoreError.conflict }
        guard input != record.input || source != record.legacySource else { return record }
        var updated = record
        updated.input = input
        updated.legacySource = source
        updated.updatedAt = TaskInput.timestamp(Date())
        updated.revision = try bump()
        if input.status == .done && record.input.status != .done {
            updated.completedAt = updated.updatedAt
        } else if input.status != .done && input.status != .archived {
            updated.completedAt = nil
        }
        if record.input.proposedAction != input.proposedAction || record.input.sourceURL != input.sourceURL {
            // Preserve confirmed sent receipts and Gmail message IDs so minor Notion formatting updates
            // never erase an already-sent audit trail.
            let hasSentReceipt = record.sentAt != nil || record.todo.emailDraftState?.receipt != nil
            if !hasSentReceipt {
                updated.emailDraftState = nil
                updated.sentAt = nil
                updated.gmailMessageID = nil
                try sql("UPDATE tasks SET email_draft_state = NULL, sent_at = NULL, gmail_message_id = NULL WHERE id = ?", [record.id])
            }
        }
        try sql("""
            UPDATE tasks SET title = ?, notes = ?, proposed_action = ?, status = ?, origin = ?, kind = ?,
            client = ?, person = ?, due = ?, priority = ?, source_url = ?, session_tool = ?, session_id = ?,
            updated_at = ?, completed_at = ?, revision = ?, legacy_source = ? WHERE id = ?
            """, fields(input) + [updated.updatedAt, updated.completedAt, String(updated.revision), source, updated.id])
        if input.status != record.input.status {
            let activation = input.status == .needsMe ? String(updated.revision) : nil
            try sql("UPDATE tasks SET activation_revision = ?, approved_at = NULL WHERE id = ?", [activation, updated.id])
        }
        if !remote, let page = updated.notionPageID, input.status != record.input.status {
            try enqueueNotionStatus(page: page, task: updated, revision: updated.revision, timestamp: updated.updatedAt)
        }
        return updated
    }

    private func enqueueNotionStatus(page: String, task: TaskRecord, revision: Int, timestamp: String) throws {
        try sql("""
            INSERT INTO notion_outbox(page_id, task_id, revision, status, edited_at, remote_status, remote_version)
            SELECT ?, id, ?, ?, ?, remote_status, remote_version FROM tasks WHERE id = ?
            ON CONFLICT(page_id) DO UPDATE SET revision = excluded.revision, status = excluded.status,
            edited_at = excluded.edited_at, remote_status = excluded.remote_status, remote_version = excluded.remote_version,
            attempted = 0, approval_at = NULL, comment_text = NULL
            """, [page, String(revision), task.input.status?.rawValue, timestamp, task.id])
    }

    private func insert(_ input: TaskInput, id: String = UUID().uuidString, key: String? = nil,
                        source: String? = nil, timestamp: String? = nil) throws -> TaskRecord {
        var input = input
        input.status = input.status ?? .needsMe
        input.origin = input.origin ?? .manual
        input.kind = input.kind ?? .task
        if let tool = input.sessionTool, let session = input.sessionID,
           try sql("SELECT 1 FROM sessions WHERE tool = ? AND session_id = ?", [tool.rawValue, session]).isEmpty {
            throw TaskStoreError.missing
        }
        let now = timestamp ?? TaskInput.timestamp(Date())
        let record = TaskRecord(id: id, input: input, createdAt: now, updatedAt: now,
                                completedAt: input.status == .done ? now : nil, revision: try bump(),
                                legacySource: source)
        try sql("""
            INSERT INTO tasks(title, notes, proposed_action, status, origin, kind, client, person, due,
            priority, source_url, session_tool, session_id, id, created_at, updated_at, completed_at, revision,
            legacy_source, dedupe_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, fields(input) + [id, now, now, record.completedAt, String(record.revision), source, key])
        if input.status == .needsMe {
            try sql("UPDATE tasks SET activation_revision = revision WHERE id = ?", [id])
        }
        return record
    }

    private func fields(_ input: TaskInput) -> [String?] {
        [input.title, input.notes, input.proposedAction, input.status?.rawValue, input.origin?.rawValue,
         input.kind?.rawValue, input.client, input.person, input.due, input.priority?.rawValue,
         input.sourceURL, input.sessionTool?.rawValue, input.sessionID]
    }

    private func replay<T: Encodable>(scope: String, key: String?, input: T,
                                     operation: () throws -> TaskRecord) throws -> TaskRecord {
        guard let key else { return try operation() }
        guard !key.isEmpty, key.utf8.count <= 256 else { throw TaskStoreError.invalid }
        let fingerprint = Self.digest(try encoder.encode(input))
        if let row = try sql("SELECT fingerprint, result FROM processed_events WHERE scope = ? AND id = ?", [scope, key]).first {
            guard row[0] == fingerprint else { throw TaskStoreError.conflict }
            return try decode(TaskRecord.self, row[1])
        }
        let record = try operation()
        let output = String(decoding: try encoder.encode(record), as: UTF8.self)
        try sql("INSERT INTO processed_events VALUES (?, ?, ?, ?)", [scope, key, fingerprint, output])
        return record
    }

    private func decode<T: Decodable>(_ type: T.Type, _ value: String?) throws -> T {
        guard let value else { throw TaskStoreError.unavailable }
        return try decoder.decode(type, from: Data(value.utf8))
    }

    private func revision() throws -> Int {
        guard let value = try sql("SELECT value FROM store_state WHERE key = 'revision'").first?.first,
              let value, let revision = Int(value) else { throw TaskStoreError.unavailable }
        return revision
    }

    private func bump() throws -> Int {
        try sql("UPDATE store_state SET value = CAST(value AS INTEGER) + 1 WHERE key = 'revision'")
        return try revision()
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try sql("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try sql("COMMIT")
            return result
        } catch {
            _ = try? sql("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    private func sql(_ statement: String, _ values: [String?] = []) throws -> [[String?]] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, statement, -1, &prepared, nil) == SQLITE_OK, let prepared else {
            throw TaskStoreError.unavailable
        }
        defer { sqlite3_finalize(prepared) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            if let value {
                result = value.withCString { sqlite3_bind_text(prepared, index, $0, Int32(value.utf8.count), transient) }
            } else {
                result = sqlite3_bind_null(prepared, index)
            }
            guard result == SQLITE_OK else { throw TaskStoreError.unavailable }
        }
        var rows: [[String?]] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(prepared)).map { column in
                    guard let bytes = sqlite3_column_text(prepared, column) else { return nil }
                    return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(prepared, column))), as: UTF8.self)
                })
            default: throw TaskStoreError.unavailable
            }
        }
    }

    private func script(_ text: String) throws {
        guard sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK else { throw TaskStoreError.unavailable }
    }

    private static func uuid(_ value: String) throws -> String {
        guard let id = UUID(uuidString: value) else { throw TaskStoreError.invalid }
        return id.uuidString
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stableUUID(_ key: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]]
            .map { $0.joined() }.joined(separator: "-").uppercased()
    }

    static func privateDirectory(_ url: URL) throws {
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else {
            throw TaskStoreError.unsafeFile
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw TaskStoreError.unsafeFile
        }
    }

    static func checkFile(_ url: URL, requirePrivate: Bool = true) throws {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT else { throw TaskStoreError.unsafeFile }
            return
        }
        guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              !requirePrivate || info.st_mode & 0o077 == 0 else { throw TaskStoreError.unsafeFile }
    }

    private static func privateFile(_ url: URL) throws {
        try checkFile(url)
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw TaskStoreError.unsafeFile }
        close(descriptor)
    }

    private static let recordJSON = """
        json_object('id', id, 'createdAt', created_at, 'updatedAt', updated_at, 'completedAt', completed_at,
        'revision', revision, 'legacySource', legacy_source, 'notionPageID', notion_page_id, 'notionPageURL', notion_page_url,
        'notionVersion', remote_version, 'importID', import_id, 'approvedAt', approved_at,
        'sentAt', sent_at, 'gmailMessageID', gmail_message_id, 'emailDraftState', json(email_draft_state),
        'input', json_object('title', title, 'notes', notes, 'proposedAction', proposed_action, 'status', status,
        'origin', origin, 'kind', kind, 'client', client, 'person', person, 'due', due, 'priority', priority,
        'sourceURL', source_url, 'sessionTool', session_tool, 'sessionID', session_id))
        """

    private static let legacyApprovalCommentsSchema = """
        CREATE TABLE notion_approval_comments(
            page_id TEXT NOT NULL, revision INTEGER NOT NULL, approval_at TEXT NOT NULL,
            PRIMARY KEY(page_id, revision)
        );
        """

    private static let tasksSchema = """
        CREATE TABLE tasks(
            id TEXT PRIMARY KEY, title TEXT NOT NULL, notes TEXT, proposed_action TEXT,
            status TEXT NOT NULL CHECK(status IN ('needs_me','in_progress','agent_review','waiting','scheduled','backlog','done','archived')),
            origin TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('task','follow_up','reminder','alert')),
            client TEXT, person TEXT, due TEXT, priority TEXT, source_url TEXT,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL, completed_at TEXT, revision INTEGER NOT NULL,
            activation_revision INTEGER, approved_at TEXT, notion_page_id TEXT UNIQUE, notion_page_url TEXT, notion_data_source_id TEXT, import_id TEXT,
            remote_status TEXT, remote_version TEXT, dedupe_key TEXT UNIQUE, legacy_source TEXT,
            session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT,
            CHECK((session_tool IS NULL) = (session_id IS NULL)),
            FOREIGN KEY(session_tool, session_id) REFERENCES sessions(tool, session_id)
        );
        """

    private static let emailSendingSchema = """
        CREATE TABLE email_send_receipts(
            task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            revision INTEGER NOT NULL, body_hash TEXT NOT NULL, reserved_at REAL NOT NULL,
            lease TEXT NOT NULL, sent_at REAL, result_revision INTEGER,
            PRIMARY KEY(task_id, revision, body_hash)
        );
        """

    private static let schema = """
        CREATE TABLE store_state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO store_state VALUES ('revision', '0');
        \(tasksSchema)
        CREATE TABLE sessions(
            tool TEXT NOT NULL, session_id TEXT NOT NULL, cwd TEXT, tty TEXT, host_bundle_id TEXT,
            agent_pid INTEGER, agent_started_at TEXT, lifecycle_state TEXT NOT NULL, current_turn TEXT,
            last_event_time TEXT NOT NULL, context_task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL,
            PRIMARY KEY(tool, session_id)
        );
        CREATE TABLE processed_events(scope TEXT NOT NULL, id TEXT NOT NULL, fingerprint TEXT NOT NULL,
            result TEXT NOT NULL, PRIMARY KEY(scope, id));
        CREATE TABLE sync_state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE notion_outbox(page_id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            revision INTEGER NOT NULL, status TEXT NOT NULL, edited_at TEXT NOT NULL,
            remote_status TEXT, remote_version TEXT, attempted INTEGER NOT NULL DEFAULT 0, approval_at TEXT, comment_text TEXT);
        \(legacyApprovalCommentsSchema)
        ALTER TABLE notion_approval_comments ADD COLUMN comment_text TEXT;
        CREATE TABLE notification_receipts(id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            delivered_at TEXT NOT NULL);
        \(emailSendingSchema)
        \(tasksIndexes)
        """

    private static let tasksIndexes = """
        CREATE INDEX tasks_status_due ON tasks(status, due);
        CREATE INDEX tasks_origin_client ON tasks(origin, client);
        CREATE INDEX tasks_session ON tasks(session_tool, session_id);
        CREATE INDEX tasks_import ON tasks(notion_data_source_id, import_id);
        """
}

extension TaskStore {
    private struct CaptureState: Codable {
        var generation = 0
        var turn: String?
        var phase: TaskSessionEvent.Kind?
        var action: String?
        var actionRevision: Int?
        var request: String?
        var reason: String?
        var time: Date?
        var headless: Bool?
        var ownsContext: Bool?
    }

    package func capture(_ event: TaskSessionEvent) throws -> TaskRecord? {
        guard !event.sessionID.isEmpty, event.sessionID.utf8.count <= 256,
              (event.turnID?.utf8.count ?? 0) <= 256, (event.cwd?.utf8.count ?? 0) <= 2048 else {
            throw TaskStoreError.invalid
        }
        return try queue.sync {
            try transaction {
                let identity = [event.tool.rawValue, event.sessionID]
                let observed = event.observedAt ?? Date()
                let process = event.process
                let linkedTask = try event.taskID.map(Self.uuid).flatMap { try find($0) }
                try sql("""
                    INSERT INTO sessions(tool, session_id, cwd, tty, agent_pid, agent_started_at, lifecycle_state, current_turn, last_event_time, context_task_id)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(tool, session_id) DO UPDATE SET
                        cwd = coalesce(excluded.cwd, cwd),
                        tty = coalesce(excluded.tty, tty),
                        agent_pid = coalesce(excluded.agent_pid, agent_pid),
                        agent_started_at = coalesce(excluded.agent_started_at, agent_started_at),
                        lifecycle_state = excluded.lifecycle_state,
                        current_turn = coalesce(excluded.current_turn, current_turn),
                        last_event_time = excluded.last_event_time,
                        context_task_id = coalesce(excluded.context_task_id, context_task_id)
                    """, identity + [event.cwd, process?.tty, process.map { String($0.pid) },
                                     process.map { String($0.started) }, event.kind.rawValue,
                                     event.turnID, TaskInput.timestamp(observed), linkedTask?.id])
                return linkedTask
            }
        }
    }

    private func saveCaptureState(_ state: CaptureState, scope: String) throws {
        try sql("INSERT OR REPLACE INTO sync_state(key, value) VALUES (?, ?)",
                [scope, String(decoding: try encoder.encode(state), as: UTF8.self)])
    }

    package func finishExitedHeadless(isRunning: (Int32, Double) -> Bool) throws {
        try queue.sync {
            try transaction {
                let candidates = try sql("""
                    SELECT tool, session_id, context_task_id, agent_pid, agent_started_at FROM sessions
                    WHERE tty = '' AND lifecycle_state NOT IN ('finished', 'interrupted')
                    """)
                for row in candidates {
                    guard let tool = row[0], let session = row[1], let id = row[2],
                          let pid = row[3].flatMap(Int32.init), let start = row[4].flatMap(Double.init),
                          !isRunning(pid, start) else { continue }
                    let scope = "capture:\(tool):\(session)"
                    guard let json = try sql("SELECT value FROM sync_state WHERE key = ?", [scope]).first?[0] else { continue }
                    var state = try decode(CaptureState.self, json)
                    guard state.headless == true else { continue }
                    if state.ownsContext == true { try finishContext(id) }
                    state.phase = .finished
                    try saveCaptureState(state, scope: scope)
                    try sql("UPDATE sessions SET lifecycle_state = 'finished' WHERE tool = ? AND session_id = ?", [tool, session])
                }
            }
        }
    }

    private func finishContext(_ id: String) throws {
        let task = try find(id)
        guard task.input.status == .waiting else { return }
        var input = task.input
        input.status = .done
        _ = try update(task, input: input, expected: nil)
    }

    private func captureContext(_ event: TaskSessionEvent, title: String, existing: String?) throws -> TaskRecord? {
        if let id = try event.taskID.map(Self.uuid) ?? existing { return try find(id) }
        let key = "context"
        let scope = "context:\(event.tool.rawValue):\(event.sessionID)"
        guard !(try captureSeen(scope, key)) else { return nil }
        let task = try insert(captureInput(event, title: title, status: .waiting))
        try saveCaptureReceipt(scope, key)
        return task
    }

    private func reduceCapture(_ event: TaskSessionEvent, title: String, state: inout CaptureState) throws {
        switch event.kind {
        case .started:
            break
        case .running:
            if event.turnID != nil, event.turnID == state.turn { return }
            try resolveCaptureAction(&state)
            state.generation += 1
            state.turn = event.turnID
            state.phase = .running
        case .waiting:
            if state.phase == .finished, event.reason == "Approval needed", event.requestID == nil { return }
            if state.phase == .waiting, state.reason == event.reason,
               event.requestID == nil || state.request == nil || state.request == event.requestID {
                state.request = state.request ?? event.requestID
                return
            }
            try resolveCaptureAction(&state)
            state.turn = event.turnID ?? state.turn
            try createCaptureAction(event, title: event.reason ?? "Input needed", context: title, state: &state)
        case .finished, .interrupted:
            if state.phase == event.kind, event.turnID == nil || event.turnID == state.turn { return }
            if event.kind == .finished, state.phase == .waiting,
               state.reason == "Input needed" { return }
            try resolveCaptureAction(&state)
            state.turn = event.turnID ?? state.turn
            try createCaptureAction(event, title: event.kind == .finished ? "Review" : "Interrupted", context: title, state: &state)
        }
    }

    private func createCaptureAction(_ event: TaskSessionEvent, title: String, context: String,
                                     state: inout CaptureState) throws {
        var input = captureInput(event, title: "\(title) · \(context)", status: .needsMe)
        input.kind = event.kind == .finished ? .task : .alert
        let action = try insert(input)
        state.action = action.id
        state.actionRevision = action.revision
        state.request = event.requestID
        state.reason = event.reason
        state.phase = event.kind
    }

    private func resolveCaptureAction(_ state: inout CaptureState) throws {
        defer {
            state.action = nil
            state.actionRevision = nil
            state.request = nil
            state.reason = nil
        }
        guard let id = state.action else { return }
        let record: TaskRecord
        do { record = try find(id) } catch TaskStoreError.missing { return }
        guard record.revision == state.actionRevision, record.input.status == .needsMe else { return }
        var input = record.input
        input.status = .done
        _ = try update(record, input: input, expected: record.revision)
    }

    private func captureInput(_ event: TaskSessionEvent, title: String, status: TodoStatus) -> TaskInput {
        var input = TaskInput(title: title)
        input.origin = event.tool == .claude ? .claude : .codex
        input.status = status
        input.sessionTool = event.tool
        input.sessionID = event.sessionID
        return input
    }

    private static func captureReceipt(_ event: TaskSessionEvent, state: CaptureState) -> String {
        if event.kind == .finished, let turn = event.turnID { return "\(turn):review" }
        if event.kind == .started {
            let process = event.process.map { "\($0.pid):\($0.started)" } ?? ""
            return "\(event.eventID):start:\(process)"
        }
        if event.kind == .waiting, let request = event.requestID { return "request:\(request)" }
        if event.kind == .running, let turn = event.turnID { return "\(turn):running" }
        if event.eventID.hasPrefix("explicit:") { return event.eventID }
        if event.kind == .running { return event.eventID }
        return "\(event.turnID ?? state.turn ?? String(state.generation)):\(event.kind.rawValue):\(event.requestID ?? event.eventID)"
    }

    private func captureSeen(_ scope: String, _ receipt: String) throws -> Bool {
        try !sql("SELECT 1 FROM processed_events WHERE scope = ? AND id = ?", [scope, receipt]).isEmpty
    }

    private func saveCaptureReceipt(_ scope: String, _ receipt: String) throws {
        try sql("INSERT INTO processed_events(scope, id, fingerprint, result) VALUES (?, ?, '', '{}')", [scope, receipt])
    }

    package func sessionLink(for taskID: String) throws -> TaskSessionLink? {
        let id = try Self.uuid(taskID)
        return try queue.sync {
            try sql("""
                SELECT t.id, s.tool, s.session_id, s.cwd, s.tty, s.agent_pid, s.agent_started_at
                FROM tasks t JOIN sessions s ON s.context_task_id = t.id
                  OR (s.tool = t.session_tool AND s.session_id = t.session_id)
                WHERE t.id = ?
                """, [id]).compactMap(Self.decodeSessionLink).first
        }
    }

    package func sessionLinks() throws -> [TaskSessionLink] {
        try queue.sync {
            try sql("""
                SELECT s.context_task_id, s.tool, s.session_id, s.cwd, s.tty, s.agent_pid, s.agent_started_at
                FROM sessions s WHERE s.context_task_id IS NOT NULL
                """).compactMap(Self.decodeSessionLink)
        }
    }

    private static func decodeSessionLink(_ row: [String?]) -> TaskSessionLink? {
        guard let id = row[0], let tool = row[1].flatMap(SessionTool.init(rawValue:)),
              let session = row[2] else { return nil }
        return TaskSessionLink(taskID: id, tool: tool, sessionID: session, cwd: row[3], tty: row[4],
                               pid: row[5].flatMap(Int32.init), started: row[6].flatMap(Double.init))
    }
}

extension TaskStore {
    package func state(_ key: String) throws -> String? {
        try queue.sync { try sql("SELECT value FROM sync_state WHERE key = ?", [key]).first?[0] }
    }

    package func setState(_ key: String, _ value: String) throws {
        _ = try queue.sync {
            try sql("INSERT OR REPLACE INTO sync_state(key, value) VALUES (?, ?)", [key, value])
        }
    }

    package func approve(id: String, revision expected: Int, at date: Date = Date(), editedBody: String? = nil) throws {
        let id = try Self.uuid(id)
        try queue.sync {
            try transaction {
                let current = try find(id)
                guard current.revision == expected, current.approvedAt == nil, current.todo.structuredAction != nil, current.todo.canReview,
                      (editedBody?.utf8.count ?? 0) <= 8192 else {
                    throw TaskStoreError.conflict
                }
                var input = current.input
                input.status = .inProgress
                let task = try update(current, input: input, expected: expected, remote: true)
                let revision = task.revision == expected ? try bump() : task.revision
                let at = TaskInput.timestamp(date)
                try sql("UPDATE tasks SET approved_at = ?, updated_at = ?, revision = ? WHERE id = ?",
                        [at, at, String(revision), id])
                if let page = task.notionPageID {
                    let comment = NotionApproval(pageID: page, revision: revision, at: at, editedBody: editedBody)
                    try sql("""
                        INSERT OR REPLACE INTO notion_outbox
                            (page_id, task_id, revision, status, edited_at, remote_status, remote_version, approval_at, comment_text)
                        SELECT ?, id, ?, status, ?, remote_status, remote_version, ?, ? FROM tasks WHERE id = ?
                        """, [page, String(revision), at, at, comment.text, id])
                    try sql("INSERT OR REPLACE INTO sync_state VALUES (?, ?)",
                            [NotionSyncState.request, UUID().uuidString])
                }
            }
        }
    }

    package func requestDraft(id: String, revision expected: Int, at date: Date = Date()) throws {
        let id = try Self.uuid(id)
        try queue.sync {
            try transaction {
                let task = try find(id)
                guard task.revision == expected, task.todo.canReview, task.todo.structuredAction == nil,
                      let page = task.notionPageID else { throw TaskStoreError.conflict }
                let at = TaskInput.timestamp(date)
                let comment = NotionApproval(pageID: page, revision: expected, at: at, draftRequest: true)
                try sql("INSERT OR IGNORE INTO notion_approval_comments VALUES (?, ?, ?, ?)",
                        [page, String(expected), at, comment.text])
                try sql("INSERT OR REPLACE INTO sync_state VALUES (?, ?)",
                        [NotionSyncState.request, UUID().uuidString])
            }
        }
    }

    func notionSyncLease() throws -> FileHandle? {
        let url = root.appendingPathComponent("notion-sync.lock")
        try Self.checkFile(url)
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw TaskStoreError.unavailable }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let busy = errno == EWOULDBLOCK
            close(descriptor)
            if busy { return nil }
            throw TaskStoreError.unavailable
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func notionApproval() throws -> NotionApproval? {
        try queue.sync {
            guard let row = try sql("""
                SELECT page_id, revision, approval_at, comment_text FROM notion_approval_comments ORDER BY revision LIMIT 1
                """).first, let pageID = row[0], let revision = row[1].flatMap(Int.init), let at = row[2]
            else { return nil }
            return NotionApproval(pageID: pageID, revision: revision, at: at, storedText: row[3])
        }
    }

    func confirmNotionApproval(_ approval: NotionApproval) throws {
        _ = try queue.sync {
            try sql("DELETE FROM notion_approval_comments WHERE page_id = ? AND revision = ?",
                    [approval.pageID, String(approval.revision)])
        }
    }

    package func notionIntent() throws -> NotionIntent? {
        try queue.sync {
            guard let row = try sql("SELECT page_id, revision, status, approval_at, comment_text FROM notion_outbox ORDER BY edited_at, revision LIMIT 1").first,
                  let page = row[0], let revision = row[1].flatMap(Int.init),
                  let status = row[2].flatMap(TodoStatus.init(rawValue:)) else { return nil }
            return NotionIntent(pageID: page, revision: revision, status: status, approvalAt: row[3], commentText: row[4])
        }
    }

    package func markNotionAttempt(_ intent: NotionIntent) throws -> Bool {
        try queue.sync {
            try sql("UPDATE notion_outbox SET attempted = 1 WHERE page_id = ? AND revision = ? RETURNING revision",
                    [intent.pageID, String(intent.revision)]).count == 1
        }
    }

    package func notionPendingCount() throws -> Int {
        try queue.sync { try sql("""
                SELECT (SELECT count(*) FROM notion_outbox) + (SELECT count(*) FROM notion_approval_comments)
                """).first?[0].flatMap(Int.init) ?? 0 }
    }

    package func notionImportCollisions() throws -> Bool {
        try queue.sync {
            try !sql("SELECT 1 FROM tasks WHERE import_id IS NOT NULL GROUP BY import_id HAVING count(*) > 1 LIMIT 1").isEmpty
        }
    }

    package func reconcileNotion(_ card: NotionCard, source: String, baseline: Bool = false,
                                acknowledgement: Int? = nil) throws {
        try queue.sync {
            try transaction {
                let previous = try sql("SELECT id, remote_status, remote_version FROM tasks WHERE notion_page_id = ?", [card.id]).first
                guard let status = NotionStatus.local(card.status), let version = Formatting.dueDate(card.version) else {
                    throw TaskStoreError.invalid
                }
                var input = card.input
                input.status = status
                let record: TaskRecord
                if let id = previous?[0] {
                    if let stored = previous?[2].flatMap(Formatting.dueDate), stored > version { return }
                    let existing = try find(id)
                    let pending = try sql("SELECT revision, status, edited_at, remote_status, attempted, approval_at, comment_text FROM notion_outbox WHERE page_id = ?", [card.id]).first
                    if let pending, let revision = pending[0].flatMap(Int.init),
                       let local = pending[2].flatMap(Formatting.dueDate) {
                        let target = NotionIntent(pageID: card.id, revision: revision,
                                                  status: pending[1].flatMap(TodoStatus.init(rawValue:)) ?? existing.todo.status,
                                                  approvalAt: pending[5]).remoteStatus
                        let echo = target == card.status
                        if let acknowledgement, acknowledgement != revision {
                            input.status = existing.input.status
                            try sql("UPDATE notion_outbox SET remote_status = ?, remote_version = ? WHERE page_id = ?",
                                    [card.status, card.version, card.id])
                        } else if echo, let approvedAt = pending[5] {
                            input.status = existing.input.status
                            try sql("INSERT OR IGNORE INTO notion_approval_comments VALUES (?, ?, ?, ?)",
                                    [card.id, String(revision), approvedAt, pending[6]])
                            try clearNotionIntent(card.id, revision: revision)
                        } else if echo, pending[4] == "1" || card.status == pending[3] {
                            input.status = existing.input.status
                            try clearNotionIntent(card.id, revision: revision)
                        } else if NotionStatus.remoteWins(previous: pending[3], current: card.status, local: local, remote: version) {
                            try clearNotionIntent(card.id, revision: revision)
                            try sql("INSERT OR REPLACE INTO sync_state VALUES ('notion.conflict', 'A newer Notion status replaced a local move.')")
                        } else if echo {
                            input.status = existing.input.status
                            try clearNotionIntent(card.id, revision: revision)
                        } else {
                            input.status = existing.input.status
                        }
                    } else if card.status == previous?[1] {
                        input.status = existing.input.status
                    }
                    record = try update(existing, input: input, expected: nil, remote: true)
                    if existing.notionPageURL != card.url, existing.revision == record.revision { _ = try bump() }
                } else {
                    if [.done, .archived].contains(status) { return }
                    record = try insert(input.validated())
                    if baseline {
                        try saveBannerReceipt(TaskBannerPolicy.activationKey(taskID: record.id, revision: String(record.revision)), taskID: record.id, at: Date())
                        if let due = record.due, let start = TaskBannerPolicy.dueStart(due), start <= Date() {
                            try saveBannerReceipt(TaskBannerPolicy.dueKey(taskID: record.id, due: due), taskID: record.id, at: Date())
                        }
                    }
                }
                try sql("""
                    UPDATE tasks SET notion_page_id = ?, notion_page_url = ?, notion_data_source_id = ?,
                    import_id = ?, remote_status = ?, remote_version = ? WHERE id = ?
                    """, [card.id, card.url, source, card.importID, card.status, card.version, record.id])
            }
        }
    }

    private func clearNotionIntent(_ page: String, revision: Int) throws {
        try sql("DELETE FROM notion_outbox WHERE page_id = ? AND revision = ?", [page, String(revision)])
    }

    package func bannerTasks() throws -> [(TaskRecord, String?)] {
        try queue.sync {
            try sql("SELECT \(Self.recordJSON), activation_revision FROM tasks WHERE status NOT IN ('done', 'archived')")
                .map { (try decode(TaskRecord.self, $0[0]), $0[1]) }
        }
    }

    package func monitorIncident(_ key: String, title: String, active: Bool) throws {
        _ = try queue.sync {
            try transaction {
                _ = try sql("DELETE FROM sync_state WHERE key = ?", ["incident:" + key])
            }
        }
    }

    package func bannerReceipts() throws -> Set<String> {
        try queue.sync { Set(try sql("SELECT id FROM notification_receipts").compactMap { $0[0] }) }
    }

    package func recordBanner(_ id: String, taskID: String, at date: Date) throws {
        try queue.sync { try saveBannerReceipt(id, taskID: taskID, at: date) }
    }

    private func saveBannerReceipt(_ id: String, taskID: String, at date: Date) throws {
        try sql("INSERT OR IGNORE INTO notification_receipts VALUES (?, ?, ?)", [id, taskID, TaskInput.timestamp(date)])
    }
}

package struct EmailSendLease {
    fileprivate let taskID: String
    fileprivate let id: String
    fileprivate let proposedAction: String?
    fileprivate let sourceURL: String?
}

extension TaskStore {
    private static let emailReceiptWindow: TimeInterval = 600

    private func migrateEmailSending() throws {
        try script(Self.tasksSchema.replacingOccurrences(of: "CREATE TABLE tasks(", with: "CREATE TABLE tasks_new("))
        let columns = """
            id, title, notes, proposed_action, status, origin, kind, client, person, due, priority, source_url,
            created_at, updated_at, completed_at, revision, activation_revision, approved_at, notion_page_id,
            notion_page_url, notion_data_source_id, import_id, remote_status, remote_version, dedupe_key,
            legacy_source, session_tool, session_id
            """
        try script("""
            INSERT INTO tasks_new (\(columns)) SELECT \(columns) FROM tasks ORDER BY rowid;
            DROP TABLE tasks;
            ALTER TABLE tasks_new RENAME TO tasks;
            \(Self.tasksIndexes)
            \(Self.emailSendingSchema)
            UPDATE tasks SET status = 'in_progress', activation_revision = NULL
            WHERE status IN ('waiting', 'needs_me')
              AND (
                remote_status = 'In progress'
                OR (approved_at IS NOT NULL AND notion_page_id IS NULL)
                OR EXISTS (SELECT 1 FROM notion_outbox WHERE task_id = tasks.id AND approval_at IS NOT NULL)
              )
              AND NOT EXISTS (
                SELECT 1 FROM notion_outbox WHERE task_id = tasks.id AND approval_at IS NULL
              );
            UPDATE notion_outbox SET status = 'in_progress' WHERE approval_at IS NOT NULL;
            """)
        guard try sql("PRAGMA foreign_key_check").isEmpty else { throw TaskStoreError.unavailable }
        _ = try bump()
    }

    private func migrateEditableEmailDrafts() throws {
        try sql("ALTER TABLE tasks ADD COLUMN email_draft_state TEXT")
        try sql("PRAGMA user_version = 6")
    }

    private func migratePurgeNonClientNoise() throws {
        let deleted = try sql("DELETE FROM tasks WHERE notion_page_id IS NULL AND (origin = 'system' OR session_tool IS NOT NULL) RETURNING id")
        try sql("UPDATE sessions SET context_task_id = NULL WHERE context_task_id IS NOT NULL AND context_task_id NOT IN (SELECT id FROM tasks)")
        if try !sql("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'notification_receipts'").isEmpty {
            try sql("DELETE FROM notification_receipts WHERE task_id NOT IN (SELECT id FROM tasks)")
        }
        if try !sql("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sync_state'").isEmpty {
            try sql("DELETE FROM sync_state WHERE key LIKE 'incident:%' OR key LIKE 'capture:%'")
        }
        if !deleted.isEmpty { _ = try bump() }
        try sql("PRAGMA user_version = 7")
    }

    private func migrateAgentReviewStatus() throws {
        // Rebuild tasks table to include 'agent_review' in status CHECK constraint while preserving email_draft_state.
        let v8TasksNew = Self.tasksSchema
            .replacingOccurrences(of: "CREATE TABLE tasks(", with: "CREATE TABLE tasks_new(")
            .replacingOccurrences(of: "session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT,",
                                  with: "session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT, email_draft_state TEXT,")
        try script(v8TasksNew)
        let columns = """
            id, title, notes, proposed_action, status, origin, kind, client, person, due, priority, source_url,
            created_at, updated_at, completed_at, revision, activation_revision, approved_at, notion_page_id,
            notion_page_url, notion_data_source_id, import_id, remote_status, remote_version, dedupe_key,
            legacy_source, session_tool, session_id, sent_at, gmail_message_id, email_draft_state
            """
        try script("""
            INSERT INTO tasks_new (\(columns)) SELECT \(columns) FROM tasks ORDER BY rowid;
            DROP TABLE tasks;
            ALTER TABLE tasks_new RENAME TO tasks;
            \(Self.tasksIndexes)
            """)
        guard try sql("PRAGMA foreign_key_check").isEmpty else { throw TaskStoreError.unavailable }
        _ = try bump()
        try sql("PRAGMA user_version = 8")
    }

    private func migrateBacklogStatus() throws {
        // Rebuild tasks table to include 'backlog' in status CHECK constraint while preserving all data.
        let v9TasksNew = Self.tasksSchema
            .replacingOccurrences(of: "CREATE TABLE tasks(", with: "CREATE TABLE tasks_new(")
            .replacingOccurrences(of: "session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT,",
                                  with: "session_tool TEXT, session_id TEXT, sent_at TEXT, gmail_message_id TEXT, email_draft_state TEXT,")
        try script(v9TasksNew)
        let columns = """
            id, title, notes, proposed_action, status, origin, kind, client, person, due, priority, source_url,
            created_at, updated_at, completed_at, revision, activation_revision, approved_at, notion_page_id,
            notion_page_url, notion_data_source_id, import_id, remote_status, remote_version, dedupe_key,
            legacy_source, session_tool, session_id, sent_at, gmail_message_id, email_draft_state
            """
        try script("""
            INSERT INTO tasks_new (\(columns)) SELECT \(columns) FROM tasks ORDER BY rowid;
            DROP TABLE tasks;
            ALTER TABLE tasks_new RENAME TO tasks;
            \(Self.tasksIndexes)
            """)
        guard try sql("PRAGMA foreign_key_check").isEmpty else { throw TaskStoreError.unavailable }
        _ = try bump()
        try sql("PRAGMA user_version = 9")
    }

    package func saveEmailDraft(item: TodoItem, replacing previous: EmailDraftState?, with state: EmailDraftState?) throws {
        let id = try Self.uuid(item.id)
        try queue.sync {
            try transaction {
                let current = try find(id).todo
                guard current.proposedAction == item.proposedAction, current.gmailDraftLink == item.gmailDraftLink,
                      current.emailDraftState == previous, current.emailDraftState?.receipt == nil,
                      current.emailDraftState?.dismissed != true,
                      (current.structuredAction?.email != nil || state?.draft != nil || current.emailDraftState?.draft != nil) else {
                    throw TaskStoreError.conflict
                }
                if try pendingEmail(taskID: id, at: Date()) { throw GmailSendingError.duplicate }
                let json = try state.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
                try sql("UPDATE tasks SET email_draft_state = ? WHERE id = ?", [json, id])
                _ = try bump()
            }
        }
    }

    private func pendingEmail(taskID: String, at date: Date) throws -> Bool {
        let cutoff = String(date.timeIntervalSince1970 - Self.emailReceiptWindow)
        return try !sql("""
            SELECT 1 FROM email_send_receipts WHERE task_id = ? AND sent_at IS NULL
              AND reserved_at > CAST(? AS REAL)
            """, [taskID, cutoff]).isEmpty
    }

    package func reserveEmail(taskID: String, revision: Int, body: String, at date: Date = Date()) throws -> EmailSendLease {
        try reserveEmail(taskID: taskID, revision: revision, body: body, at: date, reviewed: nil)
    }

    package func reserveEmail(taskID: String, revision: Int, body: String, at date: Date = Date(),
                              reviewed: TodoItem?) throws -> EmailSendLease {
        let id = try Self.uuid(taskID)
        return try queue.sync {
            try transaction {
                let cutoff = String(date.timeIntervalSince1970 - Self.emailReceiptWindow)
                try sql("DELETE FROM email_send_receipts WHERE coalesce(sent_at, reserved_at) <= CAST(? AS REAL)", [cutoff])
                let hash = Self.digest(Data(body.utf8))
                let duplicate = try sql("""
                    SELECT 1 FROM email_send_receipts WHERE task_id = ? AND (
                        sent_at IS NULL OR (body_hash = ? AND (revision = ? OR result_revision = ?))
                    )
                    """, [id, hash, String(revision), String(revision)])
                guard duplicate.isEmpty else { throw GmailSendingError.duplicate }
                let task = try find(id)
                guard task.revision == revision, task.todo.canReview,
                      (task.todo.structuredAction?.email != nil || task.todo.emailDraftState?.draft != nil) else {
                    throw TaskStoreError.conflict
                }
                if let reviewed {
                    let current = task.todo
                    guard current.emailDraftState?.receipt == nil, current.emailDraftState?.dismissed != true else {
                        throw GmailSendingError.duplicate
                    }
                    guard current.emailDraftState == reviewed.emailDraftState else { throw TaskStoreError.conflict }
                }
                let lease = EmailSendLease(taskID: id, id: UUID().uuidString,
                                           proposedAction: task.input.proposedAction, sourceURL: task.input.sourceURL)
                try sql("""
                    INSERT INTO email_send_receipts(task_id, revision, body_hash, reserved_at, lease)
                    VALUES (?, ?, ?, ?, ?)
                    """, [id, String(revision), hash, String(date.timeIntervalSince1970), lease.id])
                return lease
            }
        }
    }

    package func releaseEmail(_ lease: EmailSendLease) throws {
        _ = try queue.sync {
            try sql("DELETE FROM email_send_receipts WHERE task_id = ? AND lease = ? AND sent_at IS NULL",
                    [lease.taskID, lease.id])
        }
    }

    package func recordEmail(_ lease: EmailSendLease, messageID: String, to: [String], at date: Date = Date()) throws {
        try recordEmail(lease, messageID: messageID, to: to, at: date, draftReceipt: nil)
    }

    package func recordEmail(_ lease: EmailSendLease, messageID: String, to: [String], at date: Date,
                             draftReceipt: EmailDraftReceipt?) throws {
        try queue.sync {
            try transaction {
                let receipt = try sql("""
                    UPDATE email_send_receipts SET sent_at = ? WHERE task_id = ? AND lease = ? AND sent_at IS NULL
                    RETURNING revision
                    """, [String(date.timeIntervalSince1970), lease.taskID, lease.id])
                guard !receipt.isEmpty else { throw TaskStoreError.conflict }
                let current = try find(lease.taskID)
                var input = current.input
                if input.status != .done && input.status != .archived { input.status = .waiting }
                let task = try update(current, input: input, expected: nil, remote: true)
                let time = TaskInput.timestamp(date)
                let revision = task.revision == current.revision ? try bump() : task.revision
                // The send itself changes the task revision. Keep the same guard for the resulting card.
                try sql("UPDATE email_send_receipts SET result_revision = ? WHERE task_id = ? AND lease = ?",
                        [String(revision), lease.taskID, lease.id])
                if current.input.proposedAction == lease.proposedAction, current.input.sourceURL == lease.sourceURL {
                    let state = try draftReceipt.map {
                        String(decoding: try encoder.encode(EmailDraftState(receipt: $0)), as: UTF8.self)
                    }
                    try sql("UPDATE tasks SET sent_at = ?, gmail_message_id = ?, email_draft_state = ?, revision = ? WHERE id = ?",
                            [time, messageID, state, String(revision), task.id])
                } else {
                    try sql("UPDATE tasks SET revision = ? WHERE id = ?", [String(revision), task.id])
                }

                if let page = task.notionPageID {
                    if task.input.status == .waiting {
                        try enqueueNotionStatus(page: page, task: task, revision: revision, timestamp: time)
                    }
                    let formatter = ISO8601DateFormatter()
                    formatter.timeZone = TimeZone(identifier: "UTC")
                    let local = formatter.string(from: date)
                    let comment = "Sent from Task OS \(local): email to \(to.joined(separator: ", ")), Gmail message id \(messageID)"
                    try sql("INSERT INTO notion_approval_comments VALUES (?, ?, ?, ?)",
                            [page, String(revision), time, comment])
                    try sql("INSERT OR REPLACE INTO sync_state VALUES (?, ?)",
                            [NotionSyncState.request, UUID().uuidString])
                }
            }
        }
    }
}
