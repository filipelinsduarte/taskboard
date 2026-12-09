#if os(macOS)
import Foundation

package enum NotionSyncError: LocalizedError {
    case schema, access, missing, temporary, rateLimit

    package var errorDescription: String? {
        switch self {
        case .schema: return "Repair Notion: check the Commitments properties and Status options."
        case .access: return "Reconnect Notion: check the integration token and database access."
        case .missing: return "A Notion page or data source is unavailable. Check sharing and Sync now."
        case .temporary: return "Notion is offline or temporarily unavailable. Local changes are saved."
        case .rateLimit: return "Notion is rate-limiting requests. Sync will retry."
        }
    }

    package var needsRepair: Bool { self == .schema || self == .access || self == .missing }
}

private final class NotionSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
package final class NotionSyncService {
    package static let sourceIDKey = "notionDataSourceID"
    package static let databaseIDKey = "notionDatabaseID"
    package static let preferences = UserDefaults(suiteName: "dev.taskboard.notion") ?? .standard

    package static var sourceID: String {
        if let env = ProcessInfo.processInfo.environment["TASKBOARD_NOTION_SOURCE_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let saved = preferences.string(forKey: sourceIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        let cfgURL = BrainConfig.current.brainHome.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: cfgURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let notion = root["notion"] as? [String: Any],
           let id = (notion["data_source_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty {
            return id
        }
        return ""
    }

    private static var databaseID: String {
        if let env = ProcessInfo.processInfo.environment["TASKBOARD_NOTION_DATABASE_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env.replacingOccurrences(of: "-", with: "").lowercased()
        }
        if let saved = preferences.string(forKey: databaseIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved.replacingOccurrences(of: "-", with: "").lowercased()
        }
        let cfgURL = BrainConfig.current.brainHome.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: cfgURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let notion = root["notion"] as? [String: Any],
           let id = (notion["database_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty {
            return id.replacingOccurrences(of: "-", with: "").lowercased()
        }
        return ""
    }

    private static var sourcePath: String { "data_sources/" + sourceID }
    package typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let trace: ((String) -> Void)?
    private let transport: Transport
    private let pause: (Double) async throws -> Void
    private var active = false
    private var nextRequest = Date.distantPast

    package init(transport: Transport? = nil, pause: ((Double) async throws -> Void)? = nil,
                 trace: ((String) -> Void)? = nil) {
        self.trace = trace
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: NotionSessionDelegate(), delegateQueue: nil)
        self.transport = transport ?? { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw NotionSyncError.temporary }
            return (data, http)
        }
        self.pause = pause ?? { try await Task.sleep(for: .seconds($0)) }
    }

    package func sync(store: TaskStore, token: String, dryRun: Bool = false) async throws {
        guard !active else { return }
        guard let lease = try store.notionSyncLease() else { return }
        active = true
        defer {
            try? lease.close()
            active = false
        }
        guard !Self.sourceID.isEmpty else { throw NotionSyncError.access }
        let source = try await request(Self.sourcePath, token: token)
        if !Self.databaseID.isEmpty,
           let parent = source["parent"] as? [String: Any], let database = parent["database_id"] as? String,
           database.replacingOccurrences(of: "-", with: "").lowercased() != Self.databaseID {
            throw NotionSyncError.schema
        }
        let schema = try NotionSchema(source)
        let started = Date()
        let watermark = try store.state("notion.watermark").flatMap(Formatting.dueDate)
        let baseline = watermark == nil
        let fullAt = try store.state("notion.full").flatMap(Formatting.dueDate) ?? .distantPast
        let full = started.timeIntervalSince(fullAt) >= 3600 || baseline
        var query: [String: Any] = [:]
        if let watermark, !full {
            query["filter"] = ["timestamp": "last_edited_time",
                               "last_edited_time": ["on_or_after": Self.timestamp(watermark.addingTimeInterval(-120))]]
        }
        let tracked = try store.list().reduce(into: [String: TaskRecord]()) { records, record in
            if let id = record.notionPageID { records[id] = record }
        }
        let pages = try await paginate(Self.sourcePath + "/query", token: token, body: query)
        var seen = Set<String>()
        var skipped = Set(try store.state(NotionSyncState.skippedBodies)?
            .split(separator: ",").map(String.init) ?? [])
        for page in pages {
            let header = try schema.card(page, proposed: nil)
            seen.insert(header.id)
            if tracked[header.id] == nil, ["Done", "Archived"].contains(header.status) { continue }
            let proposed: String?
            if !full, !skipped.contains(header.id),
               let existing = tracked[header.id], existing.notionVersion == header.version {
                proposed = existing.input.proposedAction
            } else {
                proposed = try await pullProposedAction(header.id, token: token,
                    previous: tracked[header.id]?.input.proposedAction, skipped: &skipped)
            }
            let card = try schema.card(page, proposed: proposed)
            try store.reconcileNotion(card, source: Self.sourceID, baseline: baseline)
        }
        if full {
            for id in tracked.keys where !seen.contains(id) && !skipped.contains(id) {
                let page: [String: Any]
                do {
                    page = try await request("pages/" + id.lowercased(), token: token)
                } catch NotionSyncError.missing {
                    skipped.insert(id)
                    continue
                }
                let proposed = try await pullProposedAction(id, token: token,
                    previous: tracked[id]?.input.proposedAction, skipped: &skipped)
                let card = try schema.card(page, proposed: proposed)
                try store.reconcileNotion(card, source: Self.sourceID)
            }
            try store.setState("notion.full", Self.timestamp(started))
        }
        try store.setState(NotionSyncState.skippedBodies, skipped.sorted().joined(separator: ","))
        try store.setState("notion.watermark", Self.timestamp(started))
        if !dryRun { try await push(store: store, schema: schema, token: token) }
    }

    /// Immediately pulls a single newly-created or updated Notion page into the local SQLite store
    /// without waiting for a full database query or competing for the periodic sync lease.
    /// Returns the local `TaskRecord.id` if reconciled.
    package func pullSinglePage(_ pageID: String, store: TaskStore, token: String) async throws -> String? {
        let trimmed = pageID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedID: String
        if UUID(uuidString: trimmed) != nil {
            normalizedID = trimmed
        } else if trimmed.count == 32,
                  trimmed.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) {
            let a = trimmed.prefix(8)
            let b = trimmed.dropFirst(8).prefix(4)
            let c = trimmed.dropFirst(12).prefix(4)
            let d = trimmed.dropFirst(16).prefix(4)
            let e = trimmed.dropFirst(20)
            normalizedID = "\(a)-\(b)-\(c)-\(d)-\(e)"
        } else {
            return nil
        }
        let source = try await request(Self.sourcePath, token: token)
        let schema = try NotionSchema(source)
        let page = try await request("pages/" + normalizedID, token: token)
        let proposed = try? await proposedAction(normalizedID, token: token)
        let card = try schema.card(page, proposed: proposed)
        try store.reconcileNotion(card, source: Self.sourceID)
        let compact = normalizedID.replacingOccurrences(of: "-", with: "")
        return try store.list().first(where: {
            $0.notionPageID?.replacingOccurrences(of: "-", with: "").lowercased() == compact
        })?.id
    }

    private func push(store: TaskStore, schema: NotionSchema, token: String) async throws {
        while let intent = try store.notionIntent() {
            let path = "pages/" + intent.pageID.lowercased()
            let proposed = try await proposedAction(intent.pageID, token: token)
            let page = try await request(path, token: token)
            let current = try schema.card(page, proposed: proposed)
            try store.reconcileNotion(current, source: Self.sourceID)
            guard try store.markNotionAttempt(intent) else { continue }
            let requestedTarget = intent.remoteStatus
            let target: String = {
                if schema.optionIDs[requestedTarget] != nil { return requestedTarget }
                if requestedTarget == "Ready for review", schema.optionIDs["Needs confirmation"] != nil {
                    return "Needs confirmation"
                }
                return requestedTarget
            }()
            if current.status != target {
                guard let option = schema.optionIDs[target] else { throw NotionSyncError.schema }
                let body = ["properties": [schema.statusID: [schema.statusType: ["id": option]]]]
                let response = try await request(path, token: token, method: "PATCH", body: body)
                let confirmed = try schema.card(response, proposed: proposed)
                try store.reconcileNotion(confirmed, source: Self.sourceID, acknowledgement: intent.revision)
                guard confirmed.status == target else { throw NotionSyncError.schema }
            }
        }
        while let approval = try store.notionApproval() {
            do {
                try await pushApproval(approval, token: token)
            } catch NotionSyncError.access {
                // Database/page access already succeeded; HTTP 403 on /v1/comments means
                // the integration lacks Comments capability. Don't fail the whole sync.
                trace?("Skipping /v1/comments push for \(approval.pageID): comments permission unavailable (403)")
            }
            try store.confirmNotionApproval(approval)
        }
    }

    private func pushApproval(_ approval: NotionApproval, token: String) async throws {
        let previous = try await paginate("comments", token: token,
                                          query: [.init(name: "block_id", value: approval.pageID.lowercased())])
        if !previous.contains(where: { NotionSchema.plainText($0["rich_text"]) == approval.text }) {
            _ = try await request("comments", token: token, method: "POST", body: approval.payload,
                                  retry: false)
        }
    }

    private func pullProposedAction(_ id: String, token: String, previous: String?,
                                    skipped: inout Set<String>) async throws -> String? {
        do {
            let proposed = try await proposedAction(id, token: token)
            skipped.remove(id)
            return proposed
        } catch NotionSyncError.missing {
            skipped.insert(id)
            return previous
        }
    }

    private func proposedAction(_ id: String, token: String) async throws -> String? {
        let blocks = try await paginate("blocks/" + id.lowercased() + "/children", token: token)
        var lines: [String] = []
        var deferredAgentNotes: [String] = []
        var withinSection = false
        for block in blocks {
            guard let type = block["type"] as? String else { continue }
            let text = blockText(block)
            let heading = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerHeading = heading.lowercased()
            if lowerHeading.hasPrefix("proposed action:") {
                withinSection = true
                let inline = heading.dropFirst("proposed action:".count).trimmingCharacters(in: .whitespaces)
                if !inline.isEmpty { lines.append(inline) }
            } else if ["proposed action", "## proposed action"].contains(lowerHeading) {
                withinSection = true
            } else if lowerHeading.hasPrefix("## proposed action\n") || lowerHeading.hasPrefix("proposed action\n") {
                withinSection = true
                if let nl = heading.firstIndex(of: "\n") {
                    let rest = String(heading[heading.index(after: nl)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rest.isEmpty { lines.append(rest) }
                }
            } else if withinSection {
                if type.hasPrefix("heading_") { break }
                let isArchivedOriginalToggle = (type == "toggle") && lowerHeading.hasPrefix("original draft")
                let isAgentNotesToggle = (type == "toggle") && lowerHeading.hasPrefix("agent notes")
                if isArchivedOriginalToggle {
                    continue
                }
                if isAgentNotesToggle {
                    deferredAgentNotes.append(heading)
                    deferredAgentNotes += try await childText(block, token: token, depth: 0)
                    continue
                }
                if type == "bulleted_list_item" { lines.append("- " + text) }
                else { lines.append(text) }
            }
            if withinSection {
                let isArchivedOriginalToggle = (type == "toggle") && lowerHeading.hasPrefix("original draft")
                let isAgentNotesToggle = (type == "toggle") && lowerHeading.hasPrefix("agent notes")
                if !isArchivedOriginalToggle && !isAgentNotesToggle {
                    lines += try await childText(block, token: token, depth: 0)
                }
            }
            if lines.reduce(0, { $0 + $1.utf8.count }) >= 8192 { break }
        }
        if !deferredAgentNotes.isEmpty {
            let currentBytes = lines.reduce(0, { $0 + $1.utf8.count })
            if currentBytes < 8192 {
                lines.append("---")
                lines.append(contentsOf: deferredAgentNotes)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private func blockText(_ block: [String: Any]) -> String {
        guard let type = block["type"] as? String, let content = block[type] as? [String: Any] else { return "" }
        return NotionSchema.plainText(content["rich_text"])
    }

    private func childText(_ block: [String: Any], token: String, depth: Int) async throws -> [String] {
        guard depth < 4, block["has_children"] as? Bool == true,
              let id = (block["id"] as? String).flatMap(UUID.init(uuidString:)) else { return [] }
        let children = try await paginate("blocks/" + id.uuidString.lowercased() + "/children", token: token)
        var lines: [String] = []
        var bytes = 0
        for child in children {
            let text = blockText(child)
            lines.append(child["type"] as? String == "bulleted_list_item" ? "- " + text : text)
            bytes += text.utf8.count
            let nested = try await childText(child, token: token, depth: depth + 1)
            lines += nested
            bytes += nested.reduce(0) { $0 + $1.utf8.count }
            if bytes >= 8192 { break }
        }
        return lines
    }

    private func paginate(_ path: String, token: String, body: [String: Any]? = nil,
                          query: [URLQueryItem] = []) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        var cursor: String?
        var cursors = Set<String>()
        repeat {
            let response: [String: Any]
            if var body {
                body["start_cursor"] = cursor
                response = try await request(path, token: token, method: "POST", body: body)
            } else {
                response = try await request(path, token: token, cursor: cursor, query: query)
            }
            guard let rows = response["results"] as? [[String: Any]],
                  let more = response["has_more"] as? Bool else { throw NotionSyncError.schema }
            result += rows
            guard more else { return result }
            guard let next = response["next_cursor"] as? String, cursors.insert(next).inserted else {
                throw NotionSyncError.schema
            }
            cursor = next
        } while cursor != nil
        return result
    }

    private func request(_ path: String, token: String, method: String = "GET",
                         body: [String: Any]? = nil, cursor: String? = nil,
                         query: [URLQueryItem] = [], retry: Bool = true) async throws -> [String: Any] {
        guard var components = URLComponents(string: "https://api.notion.com/v1/" + path) else {
            throw NotionSyncError.schema
        }
        var parameters = query
        if let cursor { parameters.append(.init(name: "start_cursor", value: cursor)) }
        if !parameters.isEmpty { components.queryItems = parameters }
        guard let url = components.url else { throw NotionSyncError.schema }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("2025-09-03", forHTTPHeaderField: "Notion-Version")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0...3 {
            try Task.checkCancellation()
            let wait = nextRequest.timeIntervalSinceNow
            if wait > 0 { try await pause(wait) }
            nextRequest = Date().addingTimeInterval(0.5)
            var failure = NotionSyncError.temporary
            var delay = pow(2, Double(attempt)) + Double.random(in: 0...0.5)
            do {
                let (data, response) = try await transport(request)
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let missingObject = response.statusCode == 404 && object?["code"] as? String == "object_not_found"
                let detail = missingObject ? " (object_not_found)" : ""
                trace?("\(method) /v1/\(path) -> \(response.statusCode)\(detail)")
                switch response.statusCode {
                case 200...299:
                    guard let object else {
                        throw NotionSyncError.schema
                    }
                    return object
                case 400, 422: throw NotionSyncError.schema
                case 401, 403: throw NotionSyncError.access
                case 404: throw NotionSyncError.missing
                case 429, 529:
                    if object?["code"] as? String == "public_api_request_blocked" { throw NotionSyncError.access }
                    failure = .rateLimit
                    if let header = response.value(forHTTPHeaderField: "Retry-After"),
                       let seconds = Double(header), seconds.isFinite, seconds >= 0 {
                        delay = max(delay, seconds)
                    }
                    nextRequest = Date().addingTimeInterval(delay)
                case 500...599: break
                default: throw NotionSyncError.schema
                }
            } catch is URLError {
                trace?("\(method) /v1/\(path) -> no HTTP response")
                try Task.checkCancellation()
            }
            // Retry a write only after the next sync has re-read its page.
            guard retry, attempt < 3, method != "PATCH" else { throw failure }
            try await pause(delay)
            if failure == .rateLimit { nextRequest = .distantPast }
        }
        throw NotionSyncError.temporary
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
#endif
