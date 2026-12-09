import Foundation

package enum NotionStatus {
    package static func local(_ value: String) -> TodoStatus? {
        switch value {
        case "Needs confirmation", "To do": return .needsMe
        case "In progress": return .inProgress
        case "Ready for review", "Agent review": return .agentReview
        case "Waiting on others": return .waiting
        case "Backlog": return .backlog
        case "Done": return .done
        case "Archived": return .archived
        default: return nil
        }
    }

    package static func remote(_ value: TodoStatus) -> String {
        switch value {
        case .needsMe, .scheduled: return "To do"
        case .inProgress: return "In progress"
        case .agentReview: return "Ready for review"
        case .waiting: return "Waiting on others"
        case .backlog: return "Backlog"
        case .done: return "Done"
        case .archived: return "Archived"
        }
    }

    package static func remoteWins(previous: String?, current: String, local: Date, remote: Date) -> Bool {
        previous != current && remote >= local
    }
}

package struct NotionCard {
    package let id: String
    package let url: String?
    package let version: String
    package let status: String
    package let importID: String?
    package let input: TaskInput

    package init(id: String, url: String?, version: String, status: String, importID: String?, input: TaskInput) {
        self.id = id
        self.url = url
        self.version = version
        self.status = status
        self.importID = importID
        self.input = input
    }
}

package struct NotionIntent {
    package let pageID: String
    package let revision: Int
    package let status: TodoStatus
    let approvalAt: String?
    var commentText: String? = nil

    package var remoteStatus: String { NotionStatus.remote(status) }
    package var approval: NotionApproval? { approvalAt.map { NotionApproval(pageID: pageID, revision: revision, at: $0, storedText: commentText) } }
}

package struct NotionApproval {
    let pageID: String
    let revision: Int
    let at: String

    var editedBody: String? = nil
    var draftRequest = false
    var storedText: String? = nil

    package var text: String {
        if let storedText { return storedText }
        if draftRequest { return "Draft requested in Task OS \(at)" }
        let approval = "Approved in Task OS \(at): proceed with the proposed action"
        guard let editedBody else { return approval }
        return approval + "\n\nEdited email body:\n" + editedBody
    }

    package var payload: [String: Any] {
        var chunks: [[String: [String: String]]] = []
        var chunk = ""
        var units = 0
        for scalar in text.unicodeScalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            if units + width > 1900 {
                chunks.append(["text": ["content": chunk]])
                chunk = ""
                units = 0
            }
            chunk.unicodeScalars.append(scalar)
            units += width
        }
        if !chunk.isEmpty { chunks.append(["text": ["content": chunk]]) }
        return ["parent": ["page_id": pageID.lowercased()], "rich_text": chunks]
    }
}

package enum NotionSyncState {
    package static let status = "notion.status"
    package static let request = "notion.request"
    package static let skippedBodies = "notion.skipped_bodies"

    package static func successMessage(store: TaskStore) throws -> String {
        var message = "Notion synced at " + Date().formatted(date: .omitted, time: .shortened)
        if try store.notionImportCollisions() { message += " · Duplicate Import IDs in Notion" }
        if let conflict = try store.state("notion.conflict") { message += " · " + conflict }
        let skipped = try store.state(skippedBodies)?.split(separator: ",").count ?? 0
        if skipped > 0 { message += " · Unavailable Notion bodies: \(skipped)" }
        return message
    }
}
