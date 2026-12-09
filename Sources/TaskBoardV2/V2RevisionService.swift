#if os(macOS)
import Foundation
import os

struct V2RevisionMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Sendable {
        case request
        case agentReply
        case decision
    }

    let id: String
    let role: Role
    let heading: String
    let timestampLabel: String?
    let date: Date?
    let paragraphs: [String]
    var decisionBadge: String? = nil

    var bodyText: String {
        paragraphs.joined(separator: "\n\n")
    }

    /// For `.decision` bubbles, omits the standalone "Decision: ..." line because the badge renders it.
    var displayBodyText: String {
        guard role == .decision, decisionBadge != nil else { return bodyText }
        let filtered = paragraphs.filter { paragraph in
            let lower = paragraph.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !lower.hasPrefix("decision:")
        }
        return filtered.joined(separator: "\n\n")
    }
}

struct V2LatestChatDraft: Equatable, Sendable {
    let draft: V2InlineChatDraft
    let editedAt: Date?
    let precedingUserRequest: String?
}

struct V2PageInspection: Sendable {
    let messages: [V2RevisionMessage]
    let bodySourceAgent: String?
    let bodySession: V2AgentSessionInfo?
    let mentionsAlexBrain: Bool
    let proposedActionText: String?
    let liveStatus: V2LiveCardStatus
    let proposedActionEditedAt: Date?
    let latestChatDraft: V2LatestChatDraft?
}

struct V2ProposedActionSection: Equatable, Sendable {
    struct BlockRef: Equatable, Sendable {
        let id: String
        let type: String
        let plainText: String
    }

    let headingBlock: BlockRef
    let headingHadInlineText: Bool
    let inlineText: String?
    let contentBlocks: [BlockRef]
    let hasOriginalDraftToggle: Bool

    var originalSectionLines: [String] {
        var lines: [String] = []
        if let inlineText, !inlineText.isEmpty {
            lines.append(inlineText)
        }
        for block in contentBlocks {
            let trimmed = block.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if block.type == "bulleted_list_item" {
                lines.append("- " + trimmed)
            } else {
                lines.append(trimmed)
            }
        }
        return lines
    }
}

struct V2SectionEditPlan: Equatable, Sendable {
    struct PatchOp: Equatable, Sendable {
        let blockID: String
        let text: String
    }

    let headingBlockID: String?
    let clearHeadingInlineText: Bool
    let createOriginalToggleAfterID: String?
    let originalToggleHeading: String?
    let originalToggleParagraphs: [String]
    let patchOps: [PatchOp]
    let appendParagraphs: [String]
    let appendAfterBlockID: String?
    let deleteBlockIDs: [String]
    let createWholeSectionAtPageEnd: Bool
}

enum V2RevisionError: LocalizedError {
    case missingToken
    case unauthorized
    case notionError(Int)
    case networkFailure
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingToken: return "Notion isn’t connected yet. Open Connections to link it."
        case .unauthorized: return "Notion didn’t accept your connection. Try reconnecting in Connections."
        case .notionError: return "Notion couldn’t finish that request right now. Please try again."
        case .networkFailure: return "Couldn’t reach Notion. Check your internet connection."
        case .invalidResponse: return "Got an unexpected reply from Notion. Please try again."
        }
    }
}

struct V2SendRevisionResult: Sendable {
    let message: V2RevisionMessage
    let routedOK: Bool
}

struct V2DecisionResult: Sendable {
    let message: V2RevisionMessage
    let routedOK: Bool
}

private final class V2NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Handles Notion block-children reads/writes for editable proposed actions, decision records,
/// revision threads, and background agent routing via `scripts/taskos-v2-route.py`.
/// Direct Gmail delivery lives in `V2DirectSend.swift`; this service never sends external emails or messages
/// and never logs tokens or webhooks.
actor V2RevisionService {
    static let shared = V2RevisionService()

    private static let notionVersion = "2025-09-03"
    private let session: URLSession
    private var cachedToken: String?
    private var inspectionCache: [String: (inspection: V2PageInspection, fetchedAt: Date)] = [:]

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config, delegate: V2NoRedirectDelegate(), delegateQueue: nil)
    }

    private static let maxInspectionCacheEntries = 64

    /// Validates a Notion page or block identifier (hyphenated UUID or 32-char hex) before URL interpolation.
    private static func validatedNotionID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if UUID(uuidString: trimmed) != nil {
            return trimmed
        }
        if trimmed.count == 32, trimmed.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) {
            let a = trimmed.prefix(8)
            let b = trimmed.dropFirst(8).prefix(4)
            let c = trimmed.dropFirst(12).prefix(4)
            let d = trimmed.dropFirst(16).prefix(4)
            let e = trimmed.dropFirst(20)
            return "\(a)-\(b)-\(c)-\(d)-\(e)"
        }
        throw V2RevisionError.invalidResponse
    }

    // MARK: - Fetch Page Inspection (Thread + Origin Metadata + Proposed Action + Live Status)

    func inspectPage(pageID: String, forceRefresh: Bool = false) async throws -> V2PageInspection {
        let validID = try Self.validatedNotionID(pageID)
        let cacheKey = validID
        if !forceRefresh, let cached = inspectionCache[cacheKey], Date().timeIntervalSince(cached.fetchedAt) < 15 {
            return cached.inspection
        }
        let token = V2Perf.shared.begin("NotionInspect", event: "notion.inspect")
        defer { _ = V2Perf.shared.end(token, detail: String(validID.prefix(12))) }
        let blocks = try await fetchAllChildren(pageID: validID)
        let messages = Self.parseThread(from: blocks)
        let allLines = blocks.compactMap { block -> String? in
            guard let type = block["type"] as? String else { return nil }
            let txt = Self.blockPlainText(block, type: type)
            return txt.isEmpty ? nil : txt
        }
        let meta = V2OriginAgent.parseMetadata(fromLines: allLines)
        var proposedText = Self.extractProposedActionText(from: blocks)
        // Mirror NotionSyncService: expand any nested children on non-archived blocks inside Proposed action
        // (e.g. quote/callout blocks containing a Slack or email draft body).
        if let section = Self.locateProposedActionSection(in: blocks) {
            let blockByID = Dictionary(uniqueKeysWithValues: blocks.compactMap { b -> (String, [String: Any])? in
                guard let id = b["id"] as? String else { return nil }
                return (id, b)
            })
            let hasNestedContent = section.contentBlocks.contains { ref in
                guard let raw = blockByID[ref.id] else { return false }
                return (raw["has_children"] as? Bool) == true && ref.type != "toggle"
            }
            if hasNestedContent {
                var expandedLines: [String] = []
                if let inline = section.inlineText, !inline.isEmpty {
                    expandedLines.append(inline)
                }
                for ref in section.contentBlocks {
                    let trimmed = ref.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if ref.type == "code", !trimmed.isEmpty {
                        expandedLines.append("```\n\(trimmed)\n```")
                    } else if ref.type == "bulleted_list_item" {
                        expandedLines.append("- " + ref.plainText)
                    } else {
                        expandedLines.append(ref.plainText)
                    }
                    if let raw = blockByID[ref.id], (raw["has_children"] as? Bool) == true, ref.type != "toggle" {
                        if let children = try? await fetchAllChildren(pageID: ref.id) {
                            for child in children {
                                guard let ctype = child["type"] as? String else { continue }
                                let ctxt = Self.blockPlainText(child, type: ctype)
                                guard !ctxt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                                expandedLines.append(ctype == "bulleted_list_item" ? ("- " + ctxt) : ctxt)
                            }
                        }
                    }
                }
                let joined = expandedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    proposedText = joined
                }
            }
        }
        let liveStatus = V2LiveStatusParser.parse(fromBlocks: blocks)
        let proposedActionEditedAt = Self.extractProposedActionEditedAt(from: blocks)
        let latestChatDraft = Self.extractLatestChatDraft(
            from: blocks,
            proposedActionEditedAt: proposedActionEditedAt
        )
        let inspection = V2PageInspection(
            messages: messages,
            bodySourceAgent: meta.sourceAgent,
            bodySession: meta.session,
            mentionsAlexBrain: meta.mentionsAlexBrain,
            proposedActionText: proposedText,
            liveStatus: liveStatus,
            proposedActionEditedAt: proposedActionEditedAt,
            latestChatDraft: latestChatDraft
        )
        if inspectionCache.count >= Self.maxInspectionCacheEntries {
            let oldest = inspectionCache.sorted { $0.value.fetchedAt < $1.value.fetchedAt }.prefix(16)
            for (k, _) in oldest { inspectionCache.removeValue(forKey: k) }
        }
        inspectionCache[cacheKey] = (inspection, Date())
        return inspection
    }

    func fetchThread(pageID: String) async throws -> [V2RevisionMessage] {
        let blocks = try await fetchAllChildren(pageID: pageID)
        return Self.parseThread(from: blocks)
    }

    private func fetchAllChildren(pageID: String) async throws -> [[String: Any]] {
        let validID = try Self.validatedNotionID(pageID)
        var allBlocks: [[String: Any]] = []
        var cursor: String?
        var seenCursors = Set<String>()

        repeat {
            let response = try await notionRequest(
                path: "blocks/\(validID)/children",
                method: "GET",
                query: [URLQueryItem(name: "page_size", value: "100")]
                    + (cursor.map { [URLQueryItem(name: "start_cursor", value: $0)] } ?? []),
                body: nil
            )
            guard let results = response["results"] as? [[String: Any]],
                  let hasMore = response["has_more"] as? Bool else {
                throw V2RevisionError.invalidResponse
            }
            allBlocks.append(contentsOf: results)
            if hasMore, let next = response["next_cursor"] as? String, seenCursors.insert(next).inserted {
                cursor = next
            } else {
                cursor = nil
            }
        } while cursor != nil

        return allBlocks
    }

    // MARK: - Save Proposed Action Edits (Preserving "Original draft" Toggle)

    func saveProposedActionEdits(
        pageID: String,
        newParagraphs: [String],
        now: Date = Date()
    ) async throws {
        let validPageID = try Self.validatedNotionID(pageID)
        defer { inspectionCache.removeValue(forKey: validPageID) }
        let blocks = try await fetchAllChildren(pageID: validPageID)
        let plan = Self.planProposedActionEdits(blocks: blocks, newParagraphs: newParagraphs, now: now)

        if plan.createWholeSectionAtPageEnd {
            let children = Self.buildAppendChildren(heading: "Proposed action", paragraphs: plan.appendParagraphs)
            try await appendChildrenChunked(parentID: validPageID, children: children, after: nil)
            return
        }

        // Step (2): Preserve original draft in a collapsed toggle block BEFORE modifying or deleting anything.
        if let afterID = plan.createOriginalToggleAfterID,
           let toggleTitle = plan.originalToggleHeading {
            let toggleBlock = Self.buildOriginalDraftToggleBlock(
                title: toggleTitle,
                paragraphs: plan.originalToggleParagraphs
            )
            _ = try await notionRequest(
                path: "blocks/\(validPageID)/children",
                method: "PATCH",
                query: [],
                body: [
                    "children": [toggleBlock],
                    "after": afterID
                ]
            )
        }

        // Step (3a): If the heading block was a paragraph "Proposed action: <inline>", keep "Proposed action:" clean.
        if plan.clearHeadingInlineText, let headingID = plan.headingBlockID {
            let validHeadingID = try Self.validatedNotionID(headingID)
            _ = try await notionRequest(
                path: "blocks/\(validHeadingID)",
                method: "PATCH",
                query: [],
                body: [
                    "paragraph": [
                        "rich_text": Self.chunkRichText("Proposed action:")
                    ]
                ]
            )
        }

        // Step (3b): PATCH-update existing paragraph blocks in place where possible.
        for op in plan.patchOps {
            let validBlockID = try Self.validatedNotionID(op.blockID)
            let richText = Self.chunkRichText(op.text)
            let capped = Array(richText.prefix(100))
            _ = try await notionRequest(
                path: "blocks/\(validBlockID)",
                method: "PATCH",
                query: [],
                body: [
                    "paragraph": [
                        "rich_text": capped
                    ]
                ]
            )
        }

        // Step (3c): Append extra paragraphs right after the last anchor block using `after`.
        if !plan.appendParagraphs.isEmpty {
            let paragraphBlocks = Self.buildParagraphBlocks(plan.appendParagraphs)
            try await appendChildrenChunked(parentID: validPageID, children: paragraphBlocks, after: plan.appendAfterBlockID)
        }

        // Step (3d): Archive (DELETE) surplus old content blocks ONLY AFTER original copy exists and new content is written.
        for surplusID in plan.deleteBlockIDs {
            let validSurplusID = try Self.validatedNotionID(surplusID)
            _ = try await notionRequest(
                path: "blocks/\(validSurplusID)",
                method: "DELETE",
                query: [],
                body: nil
            )
        }
    }

    private func appendChildrenChunked(
        parentID: String,
        children: [[String: Any]],
        after initialAfter: String?
    ) async throws {
        guard !children.isEmpty else { return }
        let validParentID = try Self.validatedNotionID(parentID)
        var anchor = initialAfter
        var offset = 0
        while offset < children.count {
            let end = min(offset + 100, children.count)
            var body: [String: Any] = ["children": Array(children[offset..<end])]
            if let anchor {
                body["after"] = anchor
            }
            let response = try await notionRequest(
                path: "blocks/\(validParentID)/children",
                method: "PATCH",
                query: [],
                body: body
            )
            if let results = response["results"] as? [[String: Any]],
               let lastID = results.last?["id"] as? String {
                anchor = lastID
            }
            offset = end
        }
    }

    // MARK: - Append Alex Decision (Notion Mirror Only, Used by V2DecisionOutbox)

    func writeDecisionBlocksOnly(
        pageID: String,
        decision: V2DecisionKind,
        agent: V2OriginAgent,
        finalText: String,
        questionID: String? = nil,
        answer: String? = nil,
        customSentNotice: String? = nil,
        now: Date = Date()
    ) async throws -> V2RevisionMessage {
        let timestampLabel = Self.localHeadingTimestamp(now)
        let headingText = "Alex decision (\(timestampLabel))"
        let paragraphs = Self.buildDecisionParagraphs(
            decision: decision,
            agent: agent,
            finalText: finalText,
            questionID: questionID,
            answer: answer,
            customSentNotice: customSentNotice
        )
        let children = Self.buildAppendChildren(heading: headingText, paragraphs: paragraphs)
        try await appendChildrenChunked(parentID: pageID, children: children, after: nil)
        inspectionCache.removeValue(forKey: pageID.lowercased())

        return V2RevisionMessage(
            id: "local-decision-\(UUID().uuidString)",
            role: .decision,
            heading: headingText,
            timestampLabel: timestampLabel,
            date: now,
            paragraphs: paragraphs,
            decisionBadge: decision.notionLabel
        )
    }

    // MARK: - Append Alex Decision + Route to Originating Agent

    func recordDecision(
        pageID: String,
        decision: V2DecisionKind,
        agent: V2OriginAgent,
        title: String,
        notionURL: String?,
        finalText: String,
        questionID: String? = nil,
        answer: String? = nil,
        customSentNotice: String? = nil,
        now: Date = Date()
    ) async throws -> V2DecisionResult {
        let timestampLabel = Self.localHeadingTimestamp(now)
        let headingText = "Alex decision (\(timestampLabel))"
        let paragraphs = Self.buildDecisionParagraphs(
            decision: decision,
            agent: agent,
            finalText: finalText,
            questionID: questionID,
            answer: answer,
            customSentNotice: customSentNotice
        )
        let children = Self.buildAppendChildren(heading: headingText, paragraphs: paragraphs)
        try await appendChildrenChunked(parentID: pageID, children: children, after: nil)
        inspectionCache.removeValue(forKey: pageID.lowercased())

        let message = V2RevisionMessage(
            id: "local-decision-\(UUID().uuidString)",
            role: .decision,
            heading: headingText,
            timestampLabel: timestampLabel,
            date: now,
            paragraphs: paragraphs,
            decisionBadge: decision.notionLabel
        )

        let routeText: String
        switch decision {
        case .sent:
            routeText = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .send:
            routeText = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .discard:
            routeText = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Discarded by Alex"
                : finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .revise:
            routeText = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .answered:
            routeText = (answer ?? finalText).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let routedOK = await runRouteScript(
            decision: decision.cliValue,
            agent: agent,
            pageID: pageID,
            title: title,
            notionURL: notionURL ?? "",
            text: routeText,
            questionID: questionID,
            answer: answer
        )
        return V2DecisionResult(message: message, routedOK: routedOK)
    }

    // MARK: - Append Revision Request + Route to Originating Agent

    func sendRevision(
        pageID: String,
        title: String,
        notionURL: String?,
        note: String,
        agent: V2OriginAgent,
        now: Date = Date()
    ) async throws -> V2SendRevisionResult {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let timestampLabel = Self.localHeadingTimestamp(now)
        let headingText = "Revision request (\(timestampLabel))"
        let paragraphs = Self.splitParagraphs(trimmed)
        let children = Self.buildAppendChildren(heading: headingText, paragraphs: paragraphs)

        try await appendChildrenChunked(parentID: pageID, children: children, after: nil)
        if let validID = try? Self.validatedNotionID(pageID) {
            inspectionCache.removeValue(forKey: validID)
        }

        let message = V2RevisionMessage(
            id: "local-\(UUID().uuidString)",
            role: .request,
            heading: headingText,
            timestampLabel: timestampLabel,
            date: now,
            paragraphs: paragraphs
        )

        let routedOK = await runRouteScript(
            decision: V2DecisionKind.revise.cliValue,
            agent: agent,
            pageID: pageID,
            title: title,
            notionURL: notionURL ?? "",
            text: trimmed
        )
        return V2SendRevisionResult(message: message, routedOK: routedOK)
    }

    /// Appends Your card message and Gemini's immediate reply cleanly to Notion blocks
    /// without invoking legacy local routing (Chief of Staff delegation uses V2DecisionOutbox over SSH).
    func appendCardChatTurn(
        pageID: String,
        userNote: String,
        geminiReply: String,
        now: Date = Date()
    ) async throws -> V2RevisionMessage {
        let trimmedNote = userNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReply = geminiReply.trimmingCharacters(in: .whitespacesAndNewlines)
        let timestampLabel = Self.localHeadingTimestamp(now)

        let reqHeading = "Revision request (\(timestampLabel))"
        let reqParagraphs = Self.splitParagraphs(trimmedNote)
        var children = Self.buildAppendChildren(heading: reqHeading, paragraphs: reqParagraphs)

        if !trimmedReply.isEmpty {
            let replyHeading = "Message from Gemini (\(timestampLabel))"
            let replyParagraphs = Self.splitParagraphs(trimmedReply)
            children.append(contentsOf: Self.buildAppendChildren(heading: replyHeading, paragraphs: replyParagraphs))
        }

        try await appendChildrenChunked(parentID: pageID, children: children, after: nil)
        inspectionCache.removeValue(forKey: pageID.lowercased())

        return V2RevisionMessage(
            id: "local-\(UUID().uuidString)",
            role: .request,
            heading: reqHeading,
            timestampLabel: timestampLabel,
            date: now,
            paragraphs: reqParagraphs
        )
    }

    func routeLocalOnlyDecision(
        decision: V2DecisionKind,
        agent: V2OriginAgent,
        taskID: String,
        title: String,
        text: String
    ) async -> Bool {
        await runRouteScript(
            decision: decision.cliValue,
            agent: agent,
            pageID: taskID,
            title: title,
            notionURL: "",
            text: text
        )
    }

    // MARK: - Notion HTTP

    private func notionRequest(
        path: String,
        method: String,
        query: [URLQueryItem],
        body: [String: Any]?
    ) async throws -> [String: Any] {
        do {
            let token = try await loadToken(forceRefresh: false)
            return try await performRequest(path: path, method: method, query: query, body: body, token: token)
        } catch V2RevisionError.unauthorized {
            cachedToken = nil
            let token = try await loadToken(forceRefresh: true)
            return try await performRequest(path: path, method: method, query: query, body: body, token: token)
        }
    }

    private func performRequest(
        path: String,
        method: String,
        query: [URLQueryItem],
        body: [String: Any]?,
        token: String
    ) async throws -> [String: Any] {
        guard var components = URLComponents(string: "https://api.notion.com/v1/" + path) else {
            throw V2RevisionError.invalidResponse
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else { throw V2RevisionError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(Self.notionVersion, forHTTPHeaderField: "Notion-Version")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let isIdempotent = method.uppercased() == "GET"
        let retryDelays: [Double] = [1.0, 2.5]
        var lastError: Error = V2RevisionError.networkFailure

        for attempt in 0...retryDelays.count {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw V2RevisionError.invalidResponse
                }

                switch http.statusCode {
                case 200...299:
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw V2RevisionError.invalidResponse
                    }
                    return json
                case 401, 403:
                    throw V2RevisionError.unauthorized
                case 429:
                    lastError = V2RevisionError.notionError(http.statusCode)
                    if attempt < retryDelays.count {
                        var wait = retryDelays[attempt]
                        if let retryAfter = http.value(forHTTPHeaderField: "Retry-After"),
                           let secs = Double(retryAfter), secs.isFinite, secs > 0 {
                            wait = min(max(wait, secs), 6.0)
                        }
                        try await Task.sleep(for: .seconds(wait))
                        continue
                    }
                    throw lastError
                case 500...599:
                    lastError = V2RevisionError.notionError(http.statusCode)
                    // Never retry non-idempotent PATCH/DELETE on 5xx because Notion may have already applied them.
                    if isIdempotent, attempt < retryDelays.count {
                        try await Task.sleep(for: .seconds(retryDelays[attempt]))
                        continue
                    }
                    throw lastError
                default:
                    throw V2RevisionError.notionError(http.statusCode)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as V2RevisionError {
                throw err
            } catch {
                lastError = V2RevisionError.networkFailure
                if isIdempotent, attempt < retryDelays.count {
                    try await Task.sleep(for: .seconds(retryDelays[attempt]))
                    continue
                }
                throw lastError
            }
        }
        throw lastError
    }

    // MARK: - Keychain Token via V2Keychain (SecItemCopyMatching + /usr/bin/security fallback)

    func clearCachedToken() {
        cachedToken = nil
        V2Keychain.clearCache(service: V2Keychain.notionService, account: V2Keychain.notionAccount)
    }

    private func loadToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let cachedToken, !cachedToken.isEmpty {
            return cachedToken
        }
        if forceRefresh {
            V2Keychain.clearCache(service: V2Keychain.notionService, account: V2Keychain.notionAccount)
        }
        let token: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let found = V2Keychain.read(
                    service: V2Keychain.notionService,
                    account: V2Keychain.notionAccount
                ), !found.isEmpty else {
                    continuation.resume(throwing: V2RevisionError.missingToken)
                    return
                }
                continuation.resume(returning: found)
            }
        }
        cachedToken = token
        return token
    }

    // MARK: - Background Agent Routing Script (scripts/taskos-v2-route.py)

    nonisolated static var routeScriptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("mac-menubar-widget/scripts/taskos-v2-route.py")
    }

    private func runRouteScript(
        decision: String,
        agent: V2OriginAgent,
        pageID: String,
        title: String,
        notionURL: String,
        text: String,
        questionID: String? = nil,
        answer: String? = nil
    ) async -> Bool {
        let scriptPath = Self.routeScriptURL.path
        guard FileManager.default.fileExists(atPath: scriptPath) else { return false }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("taskos-v2-route-\(UUID().uuidString).txt")
        let created = FileManager.default.createFile(
            atPath: tempURL.path,
            contents: Data(text.utf8),
            attributes: [.posixPermissions: 0o600]
        )
        guard created else { return false }

        var args = [
            scriptPath,
            "--decision", decision,
            "--agent", agent.name,
            "--kind", agent.kind.rawValue,
            "--page-id", pageID,
            "--title", title,
            "--url", notionURL,
            "--text-file", tempURL.path
        ]
        if let questionID, !questionID.isEmpty {
            args.append(contentsOf: ["--question-id", questionID])
        }
        if let answer, !answer.isEmpty {
            args.append(contentsOf: ["--answer", answer])
        }
        if let tty = agent.session?.tty, !tty.isEmpty {
            args.append(contentsOf: ["--tty", tty])
        }
        if let pid = agent.session?.pid, pid > 0 {
            args.append(contentsOf: ["--pid", String(pid)])
        }
        if let sessionID = agent.session?.sessionID, !sessionID.isEmpty {
            args.append(contentsOf: ["--session-id", sessionID])
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = args
                let stdout = Pipe()
                process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice

                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }

                do {
                    try process.run()
                    final class DataBox: @unchecked Sendable { var data = Data() }
                    let outBox = DataBox()
                    let readGroup = DispatchGroup()
                    readGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        outBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }
                    if done.wait(timeout: .now() + 25.0) == .timedOut {
                        process.terminate()
                        _ = done.wait(timeout: .now() + 1.0)
                        continuation.resume(returning: false)
                        return
                    }
                    _ = readGroup.wait(timeout: .now() + 2.0)
                    if process.terminationStatus == 0 {
                        if let json = try? JSONSerialization.jsonObject(with: outBox.data) as? [String: Any],
                           let ok = json["ok"] as? Bool {
                            continuation.resume(returning: ok)
                            return
                        }
                        continuation.resume(returning: true)
                    } else {
                        continuation.resume(returning: false)
                    }
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    // MARK: - Pure Formatting, Section Planning & Parsing Helpers (Testable)

    static func localHeadingTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date) + ""
    }

    static func splitParagraphs(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !blocks.isEmpty { return blocks }
        let single = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return single.isEmpty ? [] : [single]
    }

    static func chunkRichText(_ text: String, maxUTF16Units: Int = 1900) -> [[String: Any]] {
        var chunks: [[String: Any]] = []
        var chunk = ""
        var units = 0
        for scalar in text.unicodeScalars {
            let width = scalar.value > 0xFFFF ? 2 : 1
            if units + width > maxUTF16Units {
                chunks.append(["type": "text", "text": ["content": chunk]])
                chunk = ""
                units = 0
            }
            chunk.unicodeScalars.append(scalar)
            units += width
        }
        if !chunk.isEmpty {
            chunks.append(["type": "text", "text": ["content": chunk]])
        }
        return chunks
    }

    static func buildParagraphBlocks(_ paragraphs: [String]) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        for paragraph in paragraphs {
            let richText = chunkRichText(paragraph)
            var start = 0
            while start < richText.count {
                let end = min(start + 100, richText.count)
                blocks.append([
                    "object": "block",
                    "type": "paragraph",
                    "paragraph": [
                        "rich_text": Array(richText[start..<end])
                    ]
                ])
                start = end
            }
        }
        return blocks
    }

    static func buildAppendChildren(heading: String, paragraphs: [String]) -> [[String: Any]] {
        var children: [[String: Any]] = [
            [
                "object": "block",
                "type": "heading_2",
                "heading_2": [
                    "rich_text": [
                        ["type": "text", "text": ["content": heading]]
                    ]
                ]
            ]
        ]
        children.append(contentsOf: buildParagraphBlocks(paragraphs))
        return children
    }

    static func buildOriginalDraftToggleBlock(title: String, paragraphs: [String]) -> [String: Any] {
        let safeParagraphs = paragraphs.isEmpty ? ["(No original text)"] : paragraphs
        // Notion allows at most 100 children in a single nested block creation request.
        let childBlocks = Array(buildParagraphBlocks(safeParagraphs).prefix(100))
        return [
            "object": "block",
            "type": "toggle",
            "toggle": [
                "rich_text": [
                    ["type": "text", "text": ["content": title]]
                ],
                "children": childBlocks
            ]
        ]
    }

    static func buildDecisionParagraphs(
        decision: V2DecisionKind,
        agent: V2OriginAgent,
        finalText: String,
        questionID: String? = nil,
        answer: String? = nil,
        customSentNotice: String? = nil
    ) -> [String] {
        var paragraphs: [String] = []
        if !agent.fromNotionBody {
            paragraphs.append("Source agent: \(agent.name)")
            if let sessionLine = agent.session?.notionLine {
                paragraphs.append(sessionLine)
            }
        }
        paragraphs.append("Decision: \(decision.notionLabel)")
        paragraphs.append("Route: \(agent.name)")
        if decision == .answered {
            if let questionID, !questionID.isEmpty {
                paragraphs.append("Question-ID: \(questionID)")
            }
            if let answer, !answer.isEmpty {
                paragraphs.append("Answer: \(answer)")
            }
        } else if decision == .sent {
            paragraphs.append(customSentNotice ?? "Sent directly from TaskBoard. Do not send again.")
            paragraphs.append(contentsOf: splitParagraphs(finalText))
        } else if decision == .send || decision == .revise {
            paragraphs.append(contentsOf: splitParagraphs(finalText))
        }
        return paragraphs
    }

    static func isOriginalDraftToggle(type: String, plainText: String) -> Bool {
        guard type == "toggle" else { return false }
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("original draft")
    }

    static func locateProposedActionSection(in blocks: [[String: Any]]) -> V2ProposedActionSection? {
        var hasOriginalToggle = false
        for block in blocks {
            if let type = block["type"] as? String {
                let text = blockPlainText(block, type: type)
                if isOriginalDraftToggle(type: type, plainText: text) {
                    hasOriginalToggle = true
                    break
                }
            }
        }

        var headingIndex: Int?
        var headingRef: V2ProposedActionSection.BlockRef?
        var inlineText: String?
        var headingHadInlineText = false

        for (index, block) in blocks.enumerated() {
            guard let type = block["type"] as? String,
                  let id = block["id"] as? String else { continue }
            let rawText = blockPlainText(block, type: type)
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()

            if lower.hasPrefix("proposed action:") {
                headingIndex = index
                headingRef = .init(id: id, type: type, plainText: rawText)
                let inline = String(trimmed.dropFirst("proposed action:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !inline.isEmpty {
                    inlineText = inline
                    headingHadInlineText = (type == "paragraph")
                }
                break
            } else if lower == "proposed action" || lower == "## proposed action" {
                headingIndex = index
                headingRef = .init(id: id, type: type, plainText: rawText)
                break
            }
        }

        guard let startIdx = headingIndex, let headingRef else { return nil }

        var contentBlocks: [V2ProposedActionSection.BlockRef] = []
        for idx in (startIdx + 1)..<blocks.count {
            let block = blocks[idx]
            guard let type = block["type"] as? String,
                  let id = block["id"] as? String else { continue }
            let rawText = blockPlainText(block, type: type)
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

            if type.hasPrefix("heading_") { break }
            // Skip archived "Original draft (...)" and "Agent notes / sources" toggles instead of breaking,
            // because backfilled cards often place the toggle ABOVE the Slack/email draft paragraphs.
            if isOriginalDraftToggle(type: type, plainText: trimmed) { continue }
            if type == "toggle", trimmed.lowercased().hasPrefix("agent notes") { continue }
            if trimmed.hasPrefix("#") && matchRevisionHeading(trimmed) != nil { break }

            contentBlocks.append(.init(id: id, type: type, plainText: rawText))
        }

        return V2ProposedActionSection(
            headingBlock: headingRef,
            headingHadInlineText: headingHadInlineText,
            inlineText: inlineText,
            contentBlocks: contentBlocks,
            hasOriginalDraftToggle: hasOriginalToggle
        )
    }

    static func planProposedActionEdits(
        blocks: [[String: Any]],
        newParagraphs: [String],
        now: Date = Date()
    ) -> V2SectionEditPlan {
        let cleanedNew = newParagraphs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard let section = locateProposedActionSection(in: blocks) else {
            return V2SectionEditPlan(
                headingBlockID: nil,
                clearHeadingInlineText: false,
                createOriginalToggleAfterID: nil,
                originalToggleHeading: nil,
                originalToggleParagraphs: [],
                patchOps: [],
                appendParagraphs: cleanedNew,
                appendAfterBlockID: nil,
                deleteBlockIDs: [],
                createWholeSectionAtPageEnd: true
            )
        }

        let originalLines = section.originalSectionLines
        let needsToggle = !section.hasOriginalDraftToggle && !originalLines.isEmpty
        let toggleAfterID = section.contentBlocks.last?.id ?? section.headingBlock.id
        let toggleHeading = needsToggle ? "Original draft (\(localHeadingTimestamp(now)))" : nil

        // Reuse existing paragraph blocks in place, append extras via `after`, delete surplus/non-paragraph blocks last.
        var patchOps: [V2SectionEditPlan.PatchOp] = []
        var deleteIDs: [String] = []
        var newIdx = 0
        var lastAnchorID = section.headingBlock.id

        for oldBlock in section.contentBlocks {
            if oldBlock.type == "paragraph", newIdx < cleanedNew.count {
                patchOps.append(.init(blockID: oldBlock.id, text: cleanedNew[newIdx]))
                lastAnchorID = oldBlock.id
                newIdx += 1
            } else {
                deleteIDs.append(oldBlock.id)
            }
        }

        let appendParagraphs = newIdx < cleanedNew.count ? Array(cleanedNew[newIdx...]) : []

        return V2SectionEditPlan(
            headingBlockID: section.headingBlock.id,
            clearHeadingInlineText: section.headingHadInlineText,
            createOriginalToggleAfterID: needsToggle ? toggleAfterID : nil,
            originalToggleHeading: toggleHeading,
            originalToggleParagraphs: needsToggle ? originalLines : [],
            patchOps: patchOps,
            appendParagraphs: appendParagraphs,
            appendAfterBlockID: appendParagraphs.isEmpty ? nil : lastAnchorID,
            deleteBlockIDs: deleteIDs,
            createWholeSectionAtPageEnd: false
        )
    }

    static func extractProposedActionText(from blocks: [[String: Any]]) -> String? {
        guard let section = locateProposedActionSection(in: blocks) else { return nil }
        var lines: [String] = []
        if let inline = section.inlineText, !inline.isEmpty {
            lines.append(inline)
        }
        for block in section.contentBlocks {
            let trimmed = block.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if block.type == "toggle" {
                let low = trimmed.lowercased()
                if low.hasPrefix("original draft") || low.hasPrefix("agent notes") {
                    continue
                }
            }
            if block.type == "code" {
                if !trimmed.isEmpty {
                    lines.append("```\n\(trimmed)\n```")
                }
            } else if block.type == "bulleted_list_item" {
                lines.append("- " + block.plainText)
            } else {
                lines.append(block.plainText)
            }
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func parseNotionISODate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: raw) { return d }
        let isoSimple = ISO8601DateFormatter()
        isoSimple.formatOptions = [.withInternetDateTime]
        return isoSimple.date(from: raw)
    }

    static func extractProposedActionEditedAt(from blocks: [[String: Any]]) -> Date? {
        guard let section = locateProposedActionSection(in: blocks) else { return nil }
        let contentIDs = Set(section.contentBlocks.map(\.id))
        var maxDate: Date?
        for block in blocks {
            guard let id = block["id"] as? String,
                  let type = block["type"] as? String else { continue }
            let isInSection = contentIDs.contains(id)
                || (section.headingHadInlineText && id == section.headingBlock.id)
                || isOriginalDraftToggle(type: type, plainText: blockPlainText(block, type: type))
            guard isInSection else { continue }
            let candidate = parseNotionISODate(block["last_edited_time"] as? String)
                ?? parseNotionISODate(block["created_time"] as? String)
            if let candidate, maxDate == nil || candidate > maxDate! {
                maxDate = candidate
            }
        }
        return maxDate
    }

    /// Scans card conversation sections in Notion block order for the latest rewritten `---DRAFT---`
    /// that is strictly newer than the last edit to `## Proposed action`.
    static func extractLatestChatDraft(
        from blocks: [[String: Any]],
        proposedActionEditedAt: Date?
    ) -> V2LatestChatDraft? {
        var currentRole: V2RevisionMessage.Role?
        var currentHeadingDate: Date?
        var currentMaxBlockDate: Date?
        var currentParagraphs: [String] = []
        var lastUserRequest: String?
        var newestDraft: V2LatestChatDraft?

        func flushSection() {
            defer {
                currentRole = nil
                currentHeadingDate = nil
                currentMaxBlockDate = nil
                currentParagraphs = []
            }
            guard let role = currentRole, !currentParagraphs.isEmpty else { return }
            let body = currentParagraphs.joined(separator: "\n\n")
            if role == .request {
                lastUserRequest = body
                return
            }
            guard role == .agentReply else { return }
            let extracted = V2GeminiChatService.extractInlineDraft(from: body)
            guard let draft = extracted.draft else { return }
            let sectionDate = currentMaxBlockDate ?? currentHeadingDate
            if let proposedActionEditedAt {
                guard let sectionDate, sectionDate > proposedActionEditedAt else { return }
            }
            newestDraft = V2LatestChatDraft(
                draft: draft,
                editedAt: sectionDate,
                precedingUserRequest: lastUserRequest
            )
        }

        for block in blocks {
            guard let type = block["type"] as? String else { continue }
            let rawText = blockPlainText(block, type: type)
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            let blockDate = parseNotionISODate(block["last_edited_time"] as? String)
                ?? parseNotionISODate(block["created_time"] as? String)

            let isHeadingBlock = type.hasPrefix("heading_")
            let markdownHeadingMatch = !isHeadingBlock && trimmed.hasPrefix("#")
            if isHeadingBlock || markdownHeadingMatch {
                if let matched = matchRevisionHeading(trimmed) {
                    flushSection()
                    currentRole = matched.role
                    currentHeadingDate = matched.parsedDate
                    currentMaxBlockDate = blockDate
                    continue
                } else if isHeadingBlock {
                    flushSection()
                    continue
                }
            }

            if currentRole != nil {
                guard !trimmed.isEmpty else { continue }
                if let blockDate, currentMaxBlockDate == nil || blockDate > currentMaxBlockDate! {
                    currentMaxBlockDate = blockDate
                }
                currentParagraphs.append(trimmed)
            }
        }
        flushSection()
        return newestDraft
    }

    static func parseThread(from blocks: [[String: Any]]) -> [V2RevisionMessage] {
        var messages: [V2RevisionMessage] = []
        var currentRole: V2RevisionMessage.Role?
        var currentID = ""
        var currentHeading = ""
        var currentTimestampLabel: String?
        var currentDate: Date?
        var currentParagraphs: [String] = []
        var currentDecisionBadge: String?

        func flushCurrent() {
            guard let role = currentRole else { return }
            messages.append(V2RevisionMessage(
                id: currentID,
                role: role,
                heading: currentHeading,
                timestampLabel: currentTimestampLabel,
                date: currentDate,
                paragraphs: currentParagraphs,
                decisionBadge: currentDecisionBadge
            ))
            currentRole = nil
            currentID = ""
            currentHeading = ""
            currentTimestampLabel = nil
            currentDate = nil
            currentParagraphs = []
            currentDecisionBadge = nil
        }

        let isoParser = ISO8601DateFormatter()
        isoParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoSimple = ISO8601DateFormatter()
        isoSimple.formatOptions = [.withInternetDateTime]

        for (index, block) in blocks.enumerated() {
            guard let type = block["type"] as? String else { continue }
            let rawText = blockPlainText(block, type: type)
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

            let isHeadingBlock = type.hasPrefix("heading_")
            let markdownHeadingMatch = !isHeadingBlock && trimmed.hasPrefix("#")
            if isHeadingBlock || markdownHeadingMatch {
                if let matched = matchRevisionHeading(trimmed) {
                    flushCurrent()
                    let blockID = (block["id"] as? String) ?? "rev-\(index)"
                    let fallbackDate = (block["created_time"] as? String).flatMap {
                        isoParser.date(from: $0) ?? isoSimple.date(from: $0)
                    }
                    currentRole = matched.role
                    currentID = blockID
                    currentHeading = trimmed
                    currentTimestampLabel = matched.timestampLabel
                    currentDate = matched.parsedDate ?? fallbackDate
                    continue
                } else if isHeadingBlock {
                    flushCurrent()
                    continue
                }
            }

            if currentRole != nil {
                guard !trimmed.isEmpty else { continue }
                if currentRole == .decision, currentDecisionBadge == nil {
                    let clean = trimmed.replacingOccurrences(of: "**", with: "")
                    if let match = clean.wholeMatch(of: #/(?i)^decision\s*:\s*(.+)$/#) {
                        currentDecisionBadge = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                switch type {
                case "bulleted_list_item":
                    currentParagraphs.append("• " + trimmed)
                case "numbered_list_item":
                    currentParagraphs.append(trimmed)
                case "to_do":
                    let checked = ((block[type] as? [String: Any])?["checked"] as? Bool) == true
                    currentParagraphs.append((checked ? "☑ " : "☐ ") + trimmed)
                default:
                    currentParagraphs.append(trimmed)
                }
            }
        }

        flushCurrent()
        return messages
    }

    private static func blockPlainText(_ block: [String: Any], type: String) -> String {
        guard let content = block[type] as? [String: Any],
              let richText = content["rich_text"] as? [[String: Any]] else {
            return ""
        }
        return richText.compactMap { $0["plain_text"] as? String }.joined()
    }

    static func matchRevisionHeading(_ rawHeading: String) -> (role: V2RevisionMessage.Role, timestampLabel: String?, parsedDate: Date?)? {
        var text = rawHeading.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("#") {
            text.removeFirst()
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        let role: V2RevisionMessage.Role
        if lower.hasPrefix("revision request") {
            role = .request
        } else if lower.hasPrefix("agent reply") || lower.hasPrefix("message from ") {
            role = .agentReply
        } else if lower.hasPrefix("alex decision") {
            role = .decision
        } else {
            return nil
        }

        var timestampLabel: String?
        if let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close {
            let inside = String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inside.isEmpty { timestampLabel = inside }
        }
        let parsedDate = timestampLabel.flatMap(parseHeadingDate)
        return (role, timestampLabel, parsedDate)
    }

    private final class HeadingDateParserBox: @unchecked Sendable {
        let formatters: [DateFormatter]
        let iso: ISO8601DateFormatter
        init() {
            let formats = [
                "yyyy-MM-dd HH:mm",
                "yyyy-MM-dd HH:mm:ss",
                "d MMM yyyy, HH:mm",
                "dd MMM yyyy HH:mm",
                "yyyy-MM-dd'T'HH:mm"
            ]
            let tz = TimeZone(identifier: "UTC")
            self.formatters = formats.map { fmt in
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.calendar = Calendar(identifier: .gregorian)
                f.timeZone = tz
                f.dateFormat = fmt
                return f
            }
            self.iso = ISO8601DateFormatter()
        }
    }

    private static let headingDateParsersLock = OSAllocatedUnfairLock(initialState: HeadingDateParserBox())

    static func parseHeadingDate(_ label: String) -> Date? {
        let cleaned = label
            .replacingOccurrences(of: "", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " WET", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " WEST", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return headingDateParsersLock.withLock { box in
            for formatter in box.formatters {
                if let date = formatter.date(from: cleaned) {
                    return date
                }
            }
            return box.iso.date(from: cleaned)
        }
    }
}
#endif
