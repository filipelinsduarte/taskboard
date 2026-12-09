import Foundation

package enum TaskOrigin: String, Codable, CaseIterable, Sendable {
    case manual, claude, codex, gemini, email, slack, notion, brainAgent = "brain_agent", system

    package var label: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .brainAgent: return "TaskBoard Brain"
        default: return rawValue.capitalized
        }
    }
}

package enum TaskKind: String, Codable, CaseIterable, Sendable {
    case task, followUp = "follow_up", reminder, alert

    package var label: String { self == .followUp ? "Follow-up" : rawValue.capitalized }
}

package struct TaskInput: Codable, Equatable, Sendable {
    package var title: String
    package var notes: String?
    package var proposedAction: String?
    package var status: TodoStatus?
    package var origin: TaskOrigin?
    package var kind: TaskKind?
    package var client: String?
    package var person: String?
    package var due: String?
    package var priority: TodoPriority?
    package var sourceURL: String?
    package var sessionTool: SessionTool?
    package var sessionID: String?

    package init(title: String) { self.title = title }

    func validated() throws -> Self {
        var result = self
        result.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.title.isEmpty, result.title.utf8.count <= 1024,
              [notes, proposedAction].allSatisfy({ ($0?.utf8.count ?? 0) <= 8192 }),
              [client, person, sessionID].allSatisfy({ ($0?.utf8.count ?? 0) <= 256 }),
              (sessionTool == nil) == (sessionID == nil), sessionID != "" else {
            throw TaskStoreError.invalid
        }
        if let sourceURL {
            guard sourceURL.utf8.count <= 2048,
                  let url = TodoItem.webURL(sourceURL) ?? SlackDraft.sourceLink(sourceURL),
                  url.user == nil, url.password == nil else { throw TaskStoreError.invalid }
        }
        if let due {
            guard due.utf8.count <= 64 else { throw TaskStoreError.invalid }
            guard let canonical = Self.canonicalDue(due) else { throw TaskStoreError.invalid }
            result.due = canonical
        }
        return result
    }

    static func canonicalDue(_ value: String) -> String? {
        if value.utf8.count == 10 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
            return value
        }
        return Formatting.dueDate(value).map(Self.timestamp)
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    package init(todo: TodoItem) {
        self.init(title: todo.title)
        status = todo.status
        notes = todo.notes
        client = todo.client
        priority = todo.priority
        due = todo.due.map { date in
            if todo.storeRevision == nil || Calendar.current.startOfDay(for: date) == date {
                let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
                if let year = parts.year, let month = parts.month, let day = parts.day {
                    return String(format: "%04d-%02d-%02d", year, month, day)
                }
            }
            return Self.timestamp(date)
        }
        sourceURL = todo.urlString
    }
}

package struct TaskPatch: Codable, Sendable {
    package var title: String?
    package var status: TodoStatus?
    package var revision: Int?
    package var notes: String?
    package var due: String?
    package var sourceURL: String?
    package var client: String?
    package var priority: TodoPriority?

    package init(status: TodoStatus? = nil, revision: Int? = nil) {
        self.status = status
        self.revision = revision
    }
}

package struct TaskRecord: Codable, Equatable, Sendable {
    package let id: String
    package var input: TaskInput
    package var createdAt: String
    package var updatedAt: String
    package var completedAt: String?
    package var revision: Int
    package var legacySource: String?
    package var notionPageID: String?
    package var notionPageURL: String?
    package var notionVersion: String?
    package var importID: String?
    package var approvedAt: String?
    package var sentAt: String?
    package var gmailMessageID: String?
    var emailDraftState: EmailDraftState?

    package var due: String? { input.due }

    package var todo: TodoItem {
        var item = TodoItem(title: input.title, due: due.flatMap(Formatting.dueDate),
                            source: legacySource ?? (input.origin == .manual ? nil : input.origin?.label),
                            urlString: input.sourceURL ?? notionPageURL, priority: input.priority)
        item.persistentID = id
        item.status = input.status ?? .needsMe
        item.client = input.client
        item.notes = input.notes
        item.proposedAction = input.sessionTool == nil ? input.proposedAction : TodoItem.sessionAction
        item.isApproved = approvedAt != nil
        item.canRequestDraft = notionPageID != nil
        item.kind = input.kind ?? .task
        item.origin = input.origin
        item.createdAt = Formatting.dueDate(createdAt)
        item.hasDateOnlyDue = due?.count == 10
        item.updatedAt = Formatting.dueDate(updatedAt)
        item.emailDraftState = emailDraftState
        if emailDraftState == nil, let at = sentAt.flatMap(Formatting.dueDate), let original = item.structuredAction?.email {
            item.emailDraftState = EmailDraftState(receipt: EmailDraftReceipt(
                at: at, to: GmailRecipients.addresses(in: original.toField), cc: GmailRecipients.addresses(in: original.ccField),
                bcc: GmailRecipients.addresses(in: original.bcc), subject: original.subject))
        }
        item.storeRevision = revision
        item.storeLegacySource = legacySource
        return item
    }
}

package enum TaskStoreError: LocalizedError {
    case invalid, missing, conflict, unavailable, unsafeFile, unsupportedSchema, legacyRecord(Int)

    package var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid task input."
        case .missing: return "Task or session not found."
        case .conflict: return "This request conflicts with a saved change. Reload and try again."
        case .unavailable: return "The Task OS store is unavailable."
        case .unsafeFile: return "A Task OS file or directory is unsafe."
        case .unsupportedSchema: return "The Task OS store requires a newer version."
        case let .legacyRecord(index): return "Invalid legacy task at record \(index + 1). Repair the file and retry."
        }
    }
}

package enum SessionTool: String, Codable, Sendable { case claude, codex }

package struct TaskSessionEvent: Codable, Sendable {
    package enum Kind: String, Codable, Sendable { case started, running, waiting, finished, interrupted }
    package let eventID: String
    package let tool: SessionTool
    package let sessionID: String
    package let cwd: String?
    package let kind: Kind
    package let turnID: String?
    package let taskID: String?
    var requestID: String? = nil
    var reason: String? = nil
    var observedAt: Date? = nil
    var process: SessionProcess? = nil
    var headless: Bool? = nil

    package init(eventID: String, tool: SessionTool, sessionID: String, cwd: String? = nil,
                 kind: Kind, turnID: String? = nil, taskID: String? = nil) {
        self.eventID = eventID
        self.tool = tool
        self.sessionID = sessionID
        self.cwd = cwd
        self.kind = kind
        self.turnID = turnID
        self.taskID = taskID
    }
}
