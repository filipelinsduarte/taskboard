import Foundation

package enum TodoPriority: String, CaseIterable, Sendable, Codable {
    case high, medium, low

    package var rank: Int {
        switch self {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
        }
    }
}

package enum TodoStatus: String, CaseIterable, Sendable, Codable {
    case needsMe = "needs_me"
    case inProgress = "in_progress"
    case agentReview = "agent_review"
    case waiting, scheduled, backlog, done, archived

    package static let allCases: [Self] = [.needsMe, .inProgress, .agentReview, .waiting, .scheduled, .backlog, .done]

    package var label: String {
        switch self {
        case .needsMe: return "Needs me"
        case .inProgress: return "In progress"
        case .agentReview: return "Agent review"
        case .waiting: return "Waiting on others"
        case .scheduled: return "Scheduled"
        case .backlog: return "Backlog"
        case .done: return "Done"
        case .archived: return "Archived"
        }
    }
}

package struct TodoItem: Identifiable, Sendable, Codable, Equatable {
    package var persistentID: String?
    package var title: String
    package var due: Date?
    package var source: String?
    package var urlString: String?
    package var priority: TodoPriority?
    package var status: TodoStatus = .needsMe
    package var client: String?
    package var notes: String?
    package var proposedAction: String?
    package var isApproved = false
    package var canRequestDraft = false
    package static let sessionAction = "Open the session to review"
    package var emailDraftState: EmailDraftState?
    package var gmailDraftLink: GmailDraftLink? {
        if let url, let link = GmailDraftLink(url: url) { return link }
        guard let proposedAction, proposedAction.localizedCaseInsensitiveContains("mail.google") else { return nil }
        return TaskDetailText.links(in: proposedAction).urls.lazy.compactMap(GmailDraftLink.init).first
    }
    package var structuredAction: ProposedAction? {
        let slackSource = origin == .slack || source?.trimmingCharacters(in: .whitespaces).lowercased() == "slack"
            || SlackDraft.sourceLink(urlString) != nil
        return proposedAction.flatMap { ProposedAction.parse($0, linked: gmailDraftLink != nil, slackSource: slackSource) }
    }
    package var hasMessageDraft: Bool {
        guard let action = structuredAction else { return false }
        return action.email != nil || action.slack != nil
    }
    package var displayOrigin: TaskOrigin {
        if let origin, origin != .manual { return origin }
        return SourceIcon(source: source).origin
    }
    package var isGmailBacked: Bool {
        url?.host?.lowercased() == "mail.google.com" || gmailDraftLink != nil
            || SourceIcon(source: source) == .gmail
    }
    package var actionPreview: String { structuredAction?.preview ?? "No draft yet" }
    package var canReview: Bool { status != .done && status != .archived && proposedAction != Self.sessionAction }
    package var kind: TaskKind = .task
    package var origin: TaskOrigin?
    package var createdAt: Date?
    package var hasDateOnlyDue = false
    package var updatedAt: Date?
    package var storeLegacySource: String?
    package var storeRevision: Int?
    var duplicateIndex = 0
    var fileIdentity: String?

    package init(title: String, due: Date? = nil, source: String? = nil,
                 urlString: String? = nil, priority: TodoPriority? = nil) {
        self.title = title
        self.due = due
        self.source = source
        self.urlString = urlString
        self.priority = priority
    }

    package var url: URL? { urlString.flatMap(Self.webURL) }

    package static func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    package var id: String {
        if let fileIdentity { return fileIdentity }
        let base = persistentID ?? [title, due.map { String($0.timeIntervalSince1970) } ?? "", source ?? ""]
            .map { "\($0.utf8.count):\($0)" }.joined()
        return duplicateIndex == 0 ? base : "\(base)#\(duplicateIndex)"
    }

    private enum CodingKeys: String, CodingKey {
        case persistentID = "id"
        case urlString = "url"
        case title, due, source, priority, status, client, notes, updatedAt
    }

    package init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let rawTitle = try fields.decode(String.self, forKey: .title)
        title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .title, in: fields, debugDescription: "Empty task title")
        }
        persistentID = try? fields.decode(String.self, forKey: .persistentID)
        let rawDue = try? fields.decode(String.self, forKey: .due)
        due = rawDue.flatMap(Formatting.dueDate)
        hasDateOnlyDue = rawDue?.count == 10
        source = try? fields.decode(String.self, forKey: .source)
        urlString = try? fields.decode(String.self, forKey: .urlString)
        priority = (try? fields.decode(String.self, forKey: .priority))
            .flatMap { TodoPriority(rawValue: $0.lowercased()) }
        status = (try? fields.decode(TodoStatus.self, forKey: .status)) ?? .needsMe
        client = try? fields.decode(String.self, forKey: .client)
        notes = try? fields.decode(String.self, forKey: .notes)
        updatedAt = (try? fields.decode(String.self, forKey: .updatedAt)).flatMap(Formatting.dueDate)
    }
}
