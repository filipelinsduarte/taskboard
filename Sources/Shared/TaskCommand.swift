import Foundation

package struct TaskCommand {
    private let openStore: () throws -> TaskStore
    private let captureProcess: Bool

    package init(store: TaskStore, captureProcess: Bool = false) {
        openStore = { store }
        self.captureProcess = captureProcess
    }

    package init(captureProcess: Bool = false) {
        openStore = { try TaskStore.openLive() }
        self.captureProcess = captureProcess
    }

    package func run(_ arguments: [String], input: Data = Data()) throws -> Data {
        guard let command = arguments.first else { throw TaskStoreError.invalid }
        let hasOperand = ["add", "update", "done"].contains(command)
        let operand = hasOperand ? arguments.dropFirst().first : nil
        if hasOperand && (operand == nil || operand?.hasPrefix("--") == true) { throw TaskStoreError.invalid }
        let notify = command == "session-event" && arguments.dropLast().last == "--notify-argv"
        let options = try Options((notify ? Array(arguments.dropLast()) : arguments).dropFirst(hasOperand ? 2 : 1))
        switch command {
        case "add":
            try options.allow("status", "origin", "kind", "due", "source-url", "session-tool", "session-id",
                              "idempotency-key", "notes", "client", "priority")
            guard let operand else { throw TaskStoreError.invalid }
            var task = TaskInput(title: operand)
            task.status = try options.value("status")
            task.origin = try options.value("origin")
            task.kind = try options.value("kind")
            task.due = options.values["due"]
            task.sourceURL = options.values["source-url"]
            task.sessionTool = try options.value("session-tool")
            task.sessionID = options.values["session-id"]
            task.notes = options.values["notes"]
            task.client = options.values["client"]
            task.priority = try options.value("priority")
            return try output(openStore().add(task, key: options.values["idempotency-key"]), json: options.json)
        case "update", "done":
            if command == "done" {
                try options.allow("revision", "idempotency-key")
            } else {
                try options.allow("status", "title", "revision", "idempotency-key", "due", "source-url",
                                  "notes", "client", "priority")
            }
            guard let operand else { throw TaskStoreError.invalid }
            var patch = TaskPatch(status: command == "done" ? .done : try options.value("status"))
            if let revision = options.values["revision"] {
                guard let value = Int(revision), value > 0 else { throw TaskStoreError.invalid }
                patch.revision = value
            }
            patch.title = options.values["title"]
            patch.due = options.values["due"]
            patch.sourceURL = options.values["source-url"]
            patch.notes = options.values["notes"]
            patch.client = options.values["client"]
            patch.priority = try options.value("priority")
            return try output(openStore().patch(id: operand, patch, key: options.values["idempotency-key"]),
                              json: options.json)
        case "list":
            try options.allow("status")
            let tasks = try openStore().list(status: options.value("status"))
            if options.json { return try Self.json(tasks) }
            return Data(tasks.map(Self.describe).joined(separator: "\n").utf8)
        case "session-event":
            try options.allow("tool", "task-id", "stdin", "hook", "notify-argv")
            guard notify || options.values["stdin"] == "", let tool: SessionTool = try options.value("tool") else {
                throw TaskStoreError.invalid
            }
            let payload = notify ? Data((arguments.last ?? "").utf8) : input
            let taskID = options.values["task-id"]
            let event = captureProcess
                ? try SessionCapture.decodeHook(payload, tool: tool, taskID: taskID)
                : try SessionCapture.decode(payload, tool: tool, taskID: taskID)
            guard let event, let result = try openStore().capture(event) else { return Data() }
            if options.values["hook"] != nil { return Data() }
            return try output(result, json: options.json)
        default:
            throw TaskStoreError.invalid
        }
    }

    private func output(_ task: TaskRecord, json: Bool) throws -> Data {
        try json ? Self.json(task) : Data(Self.describe(task).utf8)
    }

    private static func describe(_ task: TaskRecord) -> String {
        "\(task.id)\t\(task.input.status?.rawValue ?? "")\t\(task.input.title)"
    }

    static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    private struct Options {
        let values: [String: String]
        var json: Bool { values["json"] != nil }

        init(_ args: ArraySlice<String>) throws {
            var iterator = args.makeIterator()
            var values: [String: String] = [:]
            while let flag = iterator.next() {
                let name = String(flag.dropFirst(2))
                guard flag.hasPrefix("--"), values[name] == nil else { throw TaskStoreError.invalid }
                if ["json", "stdin", "hook", "notify-argv"].contains(name) {
                    values[name] = ""
                } else {
                    guard let value = iterator.next(), !value.hasPrefix("--") else { throw TaskStoreError.invalid }
                    values[name] = value
                }
            }
            self.values = values
        }

        func allow(_ names: String...) throws {
            guard Set(values.keys).isSubset(of: Set(names + ["json"])) else { throw TaskStoreError.invalid }
        }

        func value<T: RawRepresentable>(_ name: String) throws -> T? where T.RawValue == String {
            guard let value = values[name] else { return nil }
            guard let result = T(rawValue: value.replacingOccurrences(of: "-", with: "_")) else {
                throw TaskStoreError.invalid
            }
            return result
        }
    }
}
