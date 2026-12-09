#if os(macOS)
import Foundation

struct NotionSchema {
    static let statuses = ["Needs confirmation", "To do", "In progress", "Waiting on others", "Done", "Archived"]
    static let types = [
        "Commitment": "title", "Status": "select", "Client": "select", "Person": "rich_text",
        "Who owes it": "rich_text", "Deadline": "date", "Deadline wording": "rich_text",
        "Source": "url", "Import ID": "rich_text", "Origin": "select", "Kind": "select"
    ]
    let statusID: String
    let statusType: String
    let optionIDs: [String: String]

    init(_ object: [String: Any]) throws {
        guard let fields = object["properties"] as? [String: [String: Any]] else { throw NotionSyncError.schema }
        for (name, expected) in Self.types {
            if fields[name] == nil, ["Origin", "Kind"].contains(name) { continue }
            guard let field = fields[name], let type = field["type"] as? String,
                  let id = field["id"] as? String, !id.isEmpty else { throw NotionSyncError.schema }
            let flexible: [String: Set<String>] = [
                "Status": ["select", "status"], "Who owes it": ["select", "rich_text", "people"],
                "Source": ["url", "rich_text", "select"]
            ]
            guard (flexible[name] ?? [expected]).contains(type) else { throw NotionSyncError.schema }
        }
        guard let field = fields["Status"], let id = field["id"] as? String,
              let type = field["type"] as? String, let settings = field[type] as? [String: Any],
              let options = settings["options"] as? [[String: Any]] else { throw NotionSyncError.schema }
        var ids: [String: String] = [:]
        for option in options {
            if let name = option["name"] as? String, let id = option["id"] as? String { ids[name] = id }
        }
        guard Self.statuses.allSatisfy({ ids[$0] != nil }) else { throw NotionSyncError.schema }
        statusID = id
        statusType = type
        optionIDs = ids
    }

    func card(_ page: [String: Any], proposed: String?) throws -> NotionCard {
        guard let id = (page["id"] as? String).flatMap(UUID.init(uuidString:)),
              let version = page["last_edited_time"] as? String,
              let fields = page["properties"] as? [String: [String: Any]],
              let rawStatus = (fields["Status"]?[statusType] as? [String: Any])?["name"] as? String,
              NotionStatus.local(rawStatus) != nil else { throw NotionSyncError.schema }
        let isNotionArchived = (page["archived"] as? Bool) == true || (page["in_trash"] as? Bool) == true
        let status = isNotionArchived ? "Archived" : rawStatus

        func property(_ name: String) -> String? {
            guard let field = fields[name] else { return nil }
            if let selection = field["select"] as? [String: Any] { return selection["name"] as? String }
            if let people = field["people"] as? [[String: Any]] {
                return people.compactMap { $0["name"] as? String }.joined(separator: ", ")
            }
            if let url = field["url"] as? String { return url }
            let text = Self.plainText(field["rich_text"] ?? field["title"])
            return text.isEmpty ? nil : text
        }

        var input = TaskInput(title: Self.limit(property("Commitment") ?? "Untitled commitment", bytes: 1024))
        let origins: [String: TaskOrigin] = ["TaskBoard Brain": .brainAgent, "Claude Code": .claude, "Codex": .codex,
                                             "Manual": .manual, "Email": .email, "Slack": .slack]
        input.origin = origins[property("Origin") ?? ""] ?? .brainAgent
        let kind = property("Kind")?.replacingOccurrences(of: "-", with: "_")
        input.kind = kind.flatMap(TaskKind.init(rawValue:)) ?? .task
        input.client = property("Client").map { Self.limit($0, bytes: 256) }
        input.person = property("Person").map { Self.limit($0, bytes: 256) }
        input.due = (fields["Deadline"]?["date"] as? [String: Any])?["start"] as? String
        let rawSource = property("Source")
        input.sourceURL = rawSource.flatMap(Self.webLink)
        var context = ["Who owes it", "Deadline wording"].compactMap { key in property(key).map { "\(key): \($0)" } }
        if let rawSource, input.sourceURL == nil, !rawSource.isEmpty {
            context.insert("Source: \(rawSource)", at: 0)
        }
        input.notes = context.isEmpty ? nil : Self.limit(context.joined(separator: "\n"), bytes: 8192)
        input.proposedAction = proposed.map { Self.limit($0, bytes: 8192) }
        return NotionCard(id: id.uuidString, url: (page["url"] as? String).flatMap(Self.webLink),
                          version: version, status: status, importID: property("Import ID"), input: input)
    }

    static func plainText(_ fragments: Any?) -> String {
        (fragments as? [[String: Any]])?.compactMap { $0["plain_text"] as? String }.joined() ?? ""
    }

    private static func webLink(_ value: String) -> String? {
        guard value.utf8.count <= 2048, let url = TodoItem.webURL(value),
              url.user == nil, url.password == nil else { return nil }
        return value
    }

    private static func limit(_ text: String, bytes: Int) -> String {
        var prefix = text.utf8.prefix(bytes)
        while let index = prefix.indices.last, String(bytes: prefix, encoding: .utf8) == nil {
            prefix = prefix[..<index]
        }
        return String(decoding: prefix, as: UTF8.self)
    }
}
#endif
