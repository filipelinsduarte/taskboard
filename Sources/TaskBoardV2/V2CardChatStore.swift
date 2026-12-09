#if os(macOS)
import AppKit
import Foundation
import Observation
import os
import Shared
import SwiftUI

/// Single shared, app-level observable store for per-task Gemini chat, optimistic turns,
/// in-flight loading state, and Notion page inspections.
///
/// Both `V2RightPane` (single-click slide-over drawer) and `V2DetailOverlay` (double-click full modal)
/// observe the exact same `V2CardChatStore.shared` state keyed by canonical Notion page ID (or task ID).
/// Sending a message in either view immediately appears in both views, survives opening/closing drawers,
/// never gets stuck loading, and converges cleanly once Notion blocks sync.
@MainActor
@Observable
final class V2CardChatStore {
    static let shared = V2CardChatStore()

    struct QueuedChatTurn {
        let turnID: String
        let item: TodoItem
        let pageID: String?
        let notionURL: String?
        let agent: V2OriginAgent
        let model: V2Model
        let snapshot: V2TaskChatSnapshot
        let userMessage: String
        let chatModel: V2ChatModelOption?
        let effort: V2ChatEffortOption?
        let agentPersonaName: String?
        let agentPersonaRole: String?
        let onCompleted: ((_ delegated: Bool, _ hasInlineDraft: Bool, _ toast: String) -> Void)?
    }

    struct PersistedPendingTurn: Codable, Equatable, Sendable {
        let id: String
        let key: String
        let pageID: String?
        let taskID: String
        let title: String
        let notionURL: String?
        let agentName: String
        let agentKind: String
        let userMessage: String
        let createdAt: Date
    }

    struct CardState {
        var inspection: V2PageInspection?
        var promotedAction: V2ParsedProposedAction? = nil
        var promotedActionSetAt: Date? = nil
        var optimisticEntries: [V2ConversationEntry] = []
        var isSending: Bool = false
        var sendingStartedAt: Date? = nil
        var sendingStatusText: String = "Gemini is replying…"
        var queuedTurns: [QueuedChatTurn] = []
        var isLoadingHistory: Bool = false
        var lastUpdatedAt: Date = .distantPast
    }

    private(set) var states: [String: CardState] = [:]
    private(set) var draftTexts: [String: String] = [:]
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var activeRunIDs: [String: UUID] = [:]
    private var pendingPersistedTurns: [PersistedPendingTurn] = []
    private var didResumePendingTurns = false
    private let pendingFileURL: URL
    private static let pendingDiskQueue = DispatchQueue(label: "dev.taskboard.app.card-chat-pending", qos: .utility)

    nonisolated static var defaultPendingFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("TaskOS/taskboard-v2-card-chat-pending.json")
    }

    init(pendingFileURL: URL? = nil) {
        self.pendingFileURL = pendingFileURL ?? Self.defaultPendingFileURL
        loadPendingFromDisk()
    }

    nonisolated static func canonicalKey(pageID: String?, taskID: String) -> String {
        if let raw = pageID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw.lowercased()
        }
        return taskID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Shared Per-Card Composer Drafts (Survives Right Pane <-> Full Detail & Refreshes)

    func draftText(pageID: String?, taskID: String) -> String {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        return draftTexts[key] ?? ""
    }

    func setDraftText(_ text: String, pageID: String?, taskID: String) {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        if text.isEmpty {
            if draftTexts[key] != nil {
                draftTexts.removeValue(forKey: key)
            }
        } else if draftTexts[key] != text {
            draftTexts[key] = text
        }
    }

    func draftBinding(pageID: String?, taskID: String) -> Binding<String> {
        Binding(
            get: { [weak self] in
                self?.draftText(pageID: pageID, taskID: taskID) ?? ""
            },
            set: { [weak self] next in
                self?.setDraftText(next, pageID: pageID, taskID: taskID)
            }
        )
    }

    // MARK: - Read Accessors (Observed by both V2RightPane & V2DetailOverlay)

    func state(pageID: String?, taskID: String) -> CardState {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        return states[key] ?? CardState()
    }

    func inspection(pageID: String?, taskID: String) -> V2PageInspection? {
        state(pageID: pageID, taskID: taskID).inspection
    }

    func promotedAction(pageID: String?, taskID: String) -> V2ParsedProposedAction? {
        state(pageID: pageID, taskID: taskID).promotedAction
    }

    func setPromotedAction(_ action: V2ParsedProposedAction?, pageID: String?, taskID: String) {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        var st = states[key] ?? CardState()
        st.promotedAction = action
        st.promotedActionSetAt = action == nil ? nil : Date()
        st.lastUpdatedAt = Date()
        states[key] = st
    }

    func clearPromotedAction(pageID: String?, taskID: String) {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        guard var st = states[key], st.promotedAction != nil else { return }
        st.promotedAction = nil
        st.promotedActionSetAt = nil
        states[key] = st
    }

    /// Returns the most up-to-date parsed proposed action for a card, combining:
    /// 1. Any in-memory promoted draft (from a recent chat rewrite or saved edit)
    /// 2. The parsed `## Proposed action`, upgraded with a strictly newer `---DRAFT---` from Notion chat if present.
    func resolvedAction(
        for item: TodoItem,
        pageID: String?,
        fallbackRaw: String? = nil
    ) -> V2ParsedProposedAction? {
        let st = state(pageID: pageID, taskID: item.id)
        if let promoted = st.promotedAction {
            return promoted
        }
        let effectiveRaw = st.inspection?.proposedActionText ?? fallbackRaw
        let base: V2ParsedProposedAction?
        if let effectiveRaw, !effectiveRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = V2DraftParser.parse(item: item, overrideRaw: effectiveRaw) ?? V2DraftParser.parse(item: item)
        } else {
            base = V2DraftParser.parse(item: item)
        }
        if let latestChat = st.inspection?.latestChatDraft {
            let matchesUserChannelOverride: Bool = {
                guard let userOverride = V2ChannelChoiceStore.choice(for: item.id) else { return true }
                switch (userOverride, latestChat.draft) {
                case (.email, .email), (.slack, .slack): return true
                default: return false
                }
            }()
            if matchesUserChannelOverride,
               Self.shouldPromoteInlineDraftToPrimary(
                inlineDraft: latestChat.draft,
                existingAction: base,
                item: item,
                userMessage: latestChat.precedingUserRequest
               ) {
                return V2DraftParser.applyingInlineDraft(latestChat.draft, to: base)
            }
        }
        return base
    }

    /// Lightweight change token for SwiftUI `.onChange` so both Right Pane and Full Detail immediately
    /// update their active draft editor when a chat rewrite or Notion inspection promotes a newer draft.
    func resolvedDraftFingerprint(for item: TodoItem?, pageID: String?) -> Int {
        guard let item else { return 0 }
        let st = state(pageID: pageID, taskID: item.id)
        var hasher = Hasher()
        hasher.combine(item.id)
        if let promoted = st.promotedAction {
            hasher.combine(1)
            hasher.combine(promoted.kind.fingerprint)
        } else if let latestChat = st.inspection?.latestChatDraft {
            hasher.combine(2)
            switch latestChat.draft {
            case let .email(e):
                hasher.combine("email")
                hasher.combine(e.toLine)
                hasher.combine(e.subject)
                hasher.combine(e.body)
            case let .slack(s):
                hasher.combine("slack")
                hasher.combine(s.channel)
                hasher.combine(s.body)
            }
        } else {
            hasher.combine(0)
        }
        return hasher.finalize()
    }

    /// Decides whether an inline chat draft should automatically become the card's primary Action draft,
    /// versus staying chat-only as a side message (e.g. a Slack DM to an internal teammate on a client email card).
    nonisolated static func shouldPromoteInlineDraftToPrimary(
        inlineDraft: V2InlineChatDraft,
        existingAction: V2ParsedProposedAction?,
        item: TodoItem,
        userMessage: String?
    ) -> Bool {
        guard let existingAction else { return true }
        switch (existingAction.kind, inlineDraft) {
        case (.plain, _), (.ambiguous, _):
            return true
        case (.email, .email), (.slack, .slack):
            return true
        case let (.slack, .email(newEmail)):
            let lowMsg = (userMessage ?? "").lowercased()
            let explicitEmailSwitch = [
                "switch to email", "email instead", "gmail instead", "send by email",
                "send via email", "send over email", "should be email", "should be gmail",
                "move to email", "use email instead", "make this an email", "make it an email",
                "send this as an email", "rewrite the email", "write the email"
            ].contains { lowMsg.contains($0) }
            if explicitEmailSwitch { return true }
            return emailTargetsCardCounterparty(newEmail, item: item)
        case let (.email(oldEmail), .slack(newSlack)):
            let lowMsg = (userMessage ?? "").lowercased()
            let explicitSlackSwitch = [
                "switch to slack", "slack instead", "send on slack instead", "send via slack instead",
                "send in slack instead", "should be slack", "move to slack", "use slack instead",
                "make this a slack", "make it a slack", "turn this into a slack"
            ].contains { lowMsg.contains($0) }
            if explicitSlackSwitch { return true }
            return slackTargetsSameCounterparty(newSlack, oldEmail: oldEmail, item: item)
        }
    }

    private nonisolated static func normalizedCounterpartyTokens(from texts: [String]) -> Set<String> {
        let stopWords: Set<String> = [
            "send", "email", "slack", "gmail", "message", "draft", "reply", "follow",
            "with", "from", "about", "their", "your", "first", "report", "account",
            "link", "test", "trial", "tutorial", "acme", "acmeanalytics", "alex",
            "gmail.com", "hotmail.com", "outlook.com", "yahoo.com", "icloud.com", "com", "org", "net", "io"
        ]
        var tokens = Set<String>()
        for text in texts {
            let cleaned = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            for part in cleaned where part.count >= 3 && !stopWords.contains(part) {
                tokens.insert(part)
            }
        }
        return tokens
    }

    private nonisolated static func emailTargetsCardCounterparty(_ email: V2EditableEmailDraft, item: TodoItem) -> Bool {
        let cardTokens = normalizedCounterpartyTokens(from: [item.title, item.client ?? ""])
        guard !cardTokens.isEmpty else { return true }
        let emailTokens = normalizedCounterpartyTokens(from: [email.toLine, email.subject])
        if emailTokens.isEmpty { return true }
        return !cardTokens.isDisjoint(with: emailTokens)
    }

    private nonisolated static func slackTargetsSameCounterparty(
        _ slack: V2EditableSlackDraft,
        oldEmail: V2EditableEmailDraft,
        item: TodoItem
    ) -> Bool {
        let existingTokens = normalizedCounterpartyTokens(from: [oldEmail.toLine, item.client ?? "", item.title])
        let slackTokens = normalizedCounterpartyTokens(from: [
            slack.recipientName ?? "",
            slack.channelName ?? "",
            slack.channel
        ])
        guard !existingTokens.isEmpty, !slackTokens.isEmpty else { return false }
        return !existingTokens.isDisjoint(with: slackTokens)
    }

    /// Promotes an inline chat draft to the card's active Action draft immediately in memory,
    /// aligns channel choice, and optionally saves it back to Notion `## Proposed action`.
    @discardableResult
    func promoteInlineDraft(
        _ inlineDraft: V2InlineChatDraft,
        for item: TodoItem,
        pageID: String?,
        model: V2Model,
        persistToNotion: Bool = true
    ) -> V2ParsedProposedAction {
        let existing = resolvedAction(for: item, pageID: pageID)
        let promoted = V2DraftParser.applyingInlineDraft(inlineDraft, to: existing)
        setPromotedAction(promoted, pageID: pageID, taskID: item.id)

        switch promoted.kind {
        case .email:
            if V2ChannelChoiceStore.choice(for: item.id) == .slack {
                V2ChannelChoiceStore.setChoice(.email, for: item.id)
            } else {
                V2ActionParseCache.shared.invalidate(taskID: item.id)
            }
        case .slack:
            if V2ChannelChoiceStore.choice(for: item.id) == .email {
                V2ChannelChoiceStore.setChoice(.slack, for: item.id)
            } else {
                V2ActionParseCache.shared.invalidate(taskID: item.id)
            }
        default:
            break
        }

        if persistToNotion, let pageID {
            let paragraphs = promoted.renderNotionParagraphs()
            if !paragraphs.isEmpty {
                Task {
                    try? await V2RevisionService.shared.saveProposedActionEdits(
                        pageID: pageID,
                        newParagraphs: paragraphs
                    )
                    await MainActor.run {
                        model.pullSinglePageNow(pageID: pageID)
                    }
                    _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                }
            }
        }
        return promoted
    }

    func isSending(pageID: String?, taskID: String) -> Bool {
        state(pageID: pageID, taskID: taskID).isSending
    }

    func queuedCount(pageID: String?, taskID: String) -> Int {
        state(pageID: pageID, taskID: taskID).queuedTurns.count
    }

    func sendingStatus(pageID: String?, taskID: String) -> String {
        let st = state(pageID: pageID, taskID: taskID)
        if !st.queuedTurns.isEmpty {
            let n = st.queuedTurns.count
            return "\(st.sendingStatusText) (\(n) queued)"
        }
        return st.sendingStatusText
    }

    func isLoadingHistory(pageID: String?, taskID: String) -> Bool {
        state(pageID: pageID, taskID: taskID).isLoadingHistory
    }

    func mergedConversation(pageID: String?, taskID: String, fallbackLiveStatus: V2LiveCardStatus? = nil) -> [V2ConversationEntry] {
        let st = state(pageID: pageID, taskID: taskID)
        let base = st.inspection?.liveStatus.conversation ?? fallbackLiveStatus?.conversation ?? []
        let baseFingerprints = Set(base.map(Self.entryFingerprint))
        let baseUserBodies = Set(base.compactMap { entry -> String? in
            if case let .alexDecision(_, text) = entry.kind {
                return Self.normalizedPrefix(text, maxLen: 120)
            }
            return nil
        })
        let baseAgentBodies = Set(base.compactMap { entry -> String? in
            if case let .agentMessage(_, text) = entry.kind {
                return Self.normalizedPrefix(text, maxLen: 90)
            }
            return nil
        })

        let extra = st.optimisticEntries.filter { entry in
            if baseFingerprints.contains(Self.entryFingerprint(entry)) {
                return false
            }
            switch entry.kind {
            case let .alexDecision(_, text):
                let norm = Self.normalizedPrefix(text, maxLen: 120)
                return norm.isEmpty || !baseUserBodies.contains(norm)
            case let .agentMessage(_, text):
                let norm = Self.normalizedPrefix(text, maxLen: 90)
                return norm.isEmpty || !baseAgentBodies.contains(norm)
            case .systemRow, .agentQuestion:
                return true
            }
        }
        return base + extra
    }

    func recentConversationLines(pageID: String?, taskID: String, limit: Int = 12) -> [String] {
        mergedConversation(pageID: pageID, taskID: taskID)
            .suffix(limit)
            .compactMap { entry -> String? in
                switch entry.kind {
                case let .alexDecision(_, text):
                    return text.isEmpty ? nil : "Alex: \(text)"
                case let .agentMessage(agentName, text):
                    return text.isEmpty ? nil : "\(agentName): \(text)"
                case let .agentQuestion(q):
                    return "Agent question: \(q.question)"
                case .systemRow:
                    return nil
                }
            }
    }

    // MARK: - State Mutations

    func applyInspection(_ inspection: V2PageInspection, pageID: String?, taskID: String) {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        var st = states[key] ?? CardState()
        st.inspection = inspection
        st.isLoadingHistory = false
        st.lastUpdatedAt = Date()

        // If Notion's `## Proposed action` was edited strictly after our local promoted draft,
        // let the newer remote Notion draft take over cleanly.
        if let setAt = st.promotedActionSetAt,
           let remoteEdited = inspection.proposedActionEditedAt,
           remoteEdited > setAt.addingTimeInterval(30) {
            st.promotedAction = nil
            st.promotedActionSetAt = nil
        }

        // Prune optimistic entries that Notion now includes (keep system rows and still-pending entries)
        let serverEntries = inspection.liveStatus.conversation
        let serverFingerprints = Set(serverEntries.map(Self.entryFingerprint))
        let serverUsers = Set(serverEntries.compactMap { entry -> String? in
            if case let .alexDecision(_, text) = entry.kind { return Self.normalizedPrefix(text, maxLen: 120) }
            return nil
        })
        let serverAgents = Set(serverEntries.compactMap { entry -> String? in
            if case let .agentMessage(_, text) = entry.kind { return Self.normalizedPrefix(text, maxLen: 90) }
            return nil
        })

        st.optimisticEntries.removeAll { entry in
            if serverFingerprints.contains(Self.entryFingerprint(entry)) { return true }
            switch entry.kind {
            case let .alexDecision(_, text):
                let norm = Self.normalizedPrefix(text, maxLen: 120)
                return !norm.isEmpty && serverUsers.contains(norm)
            case let .agentMessage(_, text):
                let norm = Self.normalizedPrefix(text, maxLen: 90)
                return !norm.isEmpty && serverAgents.contains(norm)
            case .systemRow, .agentQuestion:
                return false
            }
        }
        states[key] = st
    }

    func appendOptimisticEntry(_ entry: V2ConversationEntry, pageID: String?, taskID: String) {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        var st = states[key] ?? CardState()
        st.optimisticEntries.append(entry)
        states[key] = st
    }

    @discardableResult
    func loadInspection(pageID: String, taskID: String, forceRefresh: Bool = false) async -> V2PageInspection? {
        let key = Self.canonicalKey(pageID: pageID, taskID: taskID)
        var st = states[key] ?? CardState()
        let showLoader = st.inspection == nil
        if showLoader {
            st.isLoadingHistory = true
            states[key] = st
        }
        do {
            let inspection = try await V2RevisionService.shared.inspectPage(pageID: pageID, forceRefresh: forceRefresh)
            applyInspection(inspection, pageID: pageID, taskID: taskID)
            return inspection
        } catch {
            var cur = states[key] ?? CardState()
            cur.isLoadingHistory = false
            states[key] = cur
            return cur.inspection
        }
    }

    // MARK: - Unified App-Level Card Chat Send (Decoupled from View Lifecycles)

    /// Recovers any card chat message that was mid-flight when TaskBoard closed or restarted,
    /// delivering it straight to Chief of Staff via durable outbox so no message is ever lost.
    func resumePendingTurns(model: V2Model) {
        guard !didResumePendingTurns else { return }
        didResumePendingTurns = true
        guard !pendingPersistedTurns.isEmpty else { return }
        let stale = pendingPersistedTurns
        pendingPersistedTurns = []
        persistPendingToDisk()

        for saved in stale {
            let agent = V2OriginAgent(
                name: saved.agentName,
                kind: V2RouteKind(rawValue: saved.agentKind) ?? .brain,
                session: nil,
                fromNotionBody: false
            )
            _ = V2DecisionOutbox.shared.enqueueDecision(
                pageID: saved.pageID,
                taskID: saved.taskID,
                title: saved.title,
                notionURL: saved.notionURL,
                decision: .revise,
                agent: agent,
                finalText: saved.userMessage,
                mirrorToNotion: saved.pageID != nil
            )
            if let matched = model.items.first(where: { $0.id == saved.taskID }), matched.status != .inProgress {
                _ = model.move(id: matched.id, to: .inProgress)
            }
            var st = states[saved.key] ?? CardState()
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-recovered-user-\(saved.id)",
                    kind: .alexDecision(label: "Message", text: saved.userMessage),
                    timestampLabel: Self.localNowLabel(),
                    isOptimistic: true
                )
            )
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-recovered-sys-\(saved.id)",
                    kind: .systemRow(text: "Recovered pending message and sent to Chief of Staff on Brain host."),
                    timestampLabel: Self.localNowLabel(),
                    isOptimistic: true
                )
            )
            states[saved.key] = st
        }
    }

    func sendCardChat(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent,
        model: V2Model,
        snapshot: V2TaskChatSnapshot,
        userMessage: String,
        chatModel: V2ChatModelOption? = nil,
        effort: V2ChatEffortOption? = nil,
        agentPersonaName: String? = nil,
        agentPersonaRole: String? = nil,
        onCompleted: ((_ delegated: Bool, _ hasInlineDraft: Bool, _ toast: String) -> Void)? = nil
    ) {
        let note = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }

        // Feed every card chat turn into the continuous conversation self-learning engine.
        V2GeminiChatService.triggerConversationLearning(
            source: "Card chat (\(item.title))",
            userText: note
        )

        // Smart local fast-path: if Alex asks in card chat to move/save/open a video, zip, or file
        // into his MacBook Downloads and this card already has a matching deliverable on Brain host,
        // pull it straight into ~/Downloads locally in seconds without waiting for a Brain host coding session!
        if let localMatch = Self.matchLocalDeliverableTransferRequest(
            userMessage: note,
            deliverables: model.deliverables(for: item)
        ) {
            let key = Self.canonicalKey(pageID: pageID, taskID: item.id)
            let tsNow = Self.localNowLabel()
            var st = states[key] ?? CardState()
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-user-\(UUID().uuidString)",
                    kind: .alexDecision(label: "Message", text: note),
                    timestampLabel: tsNow,
                    isOptimistic: true
                )
            )
            st.isSending = true
            st.sendingStartedAt = Date()
            st.sendingStatusText = "Pulling \(localMatch.item.shortName) to your Downloads…"
            states[key] = st

            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let savedURL = try await model.liveSessions.saveDeliverableToDownloads(
                        localMatch.item,
                        openAfter: localMatch.openAfter,
                        revealInFinder: !localMatch.openAfter
                    )
                    let reply = localMatch.openAfter
                        ? "Done. Pulled `\(savedURL.lastPathComponent)` from Brain host into your MacBook Downloads (`~/Downloads/\(savedURL.lastPathComponent)`) and opened it for you."
                        : "Done. Pulled `\(savedURL.lastPathComponent)` from Brain host straight into your MacBook Downloads (`~/Downloads/\(savedURL.lastPathComponent)`) and revealed it in Finder."
                    var cur = self.states[key] ?? CardState()
                    cur.isSending = false
                    cur.sendingStartedAt = nil
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-local-pull-\(UUID().uuidString)",
                            kind: .agentMessage(agentName: "TaskBoard", text: reply),
                            timestampLabel: Self.localNowLabel(),
                            isOptimistic: true
                        )
                    )
                    self.states[key] = cur
                    onCompleted?(false, false, "Saved \(savedURL.lastPathComponent) to Downloads")
                    if let pageID {
                        _ = try? await V2RevisionService.shared.appendCardChatTurn(
                            pageID: pageID,
                            userNote: note,
                            geminiReply: reply
                        )
                        _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                    }
                } catch {
                    var reset = self.states[key] ?? CardState()
                    reset.isSending = false
                    reset.sendingStartedAt = nil
                    self.states[key] = reset
                    // Fall back to standard Gemini + Brain host brain-tools macbook send-file path
                    self.sendCardChatToGemini(
                        item: item,
                        pageID: pageID,
                        notionURL: notionURL,
                        agent: agent,
                        model: model,
                        snapshot: snapshot,
                        note: note,
                        alreadyAppendedUserBubble: true,
                        chatModel: chatModel,
                        effort: effort,
                        agentPersonaName: agentPersonaName,
                        agentPersonaRole: agentPersonaRole,
                        onCompleted: onCompleted
                    )
                }
            }
            return
        }

        // Smart local fast-path 2: if Alex asks to copy an existing prompt deliverable (e.g. LOVABLE-PROMPT.md)
        // to his MacBook clipboard and this card already has it on Brain host, copy it locally in ~1s!
        if let clipItem = Self.matchLocalClipboardCopyRequest(
            userMessage: note,
            deliverables: model.deliverables(for: item)
        ) {
            let key = Self.canonicalKey(pageID: pageID, taskID: item.id)
            let tsNow = Self.localNowLabel()
            var st = states[key] ?? CardState()
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-user-\(UUID().uuidString)",
                    kind: .alexDecision(label: "Message", text: note),
                    timestampLabel: tsNow,
                    isOptimistic: true
                )
            )
            st.isSending = true
            st.sendingStartedAt = Date()
            st.sendingStatusText = "Copying \(clipItem.shortName) to your clipboard…"
            states[key] = st

            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text = await model.liveSessions.readDeliverableText(clipItem),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    let firstLine = text.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first(where: { !$0.isEmpty }) ?? ""
                    let reply = firstLine.isEmpty
                        ? "Done. Copied `\(clipItem.shortName)` straight to your MacBook clipboard."
                        : "Done. Copied `\(clipItem.shortName)` straight to your MacBook clipboard (starts with: \"\(String(firstLine.prefix(110)))\")."
                    var cur = self.states[key] ?? CardState()
                    cur.isSending = false
                    cur.sendingStartedAt = nil
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-local-clip-\(UUID().uuidString)",
                            kind: .agentMessage(agentName: "TaskBoard", text: reply),
                            timestampLabel: Self.localNowLabel(),
                            isOptimistic: true
                        )
                    )
                    self.states[key] = cur
                    onCompleted?(false, false, "Copied \(clipItem.shortName) to clipboard")
                    if let pageID {
                        _ = try? await V2RevisionService.shared.appendCardChatTurn(
                            pageID: pageID,
                            userNote: note,
                            geminiReply: reply
                        )
                        _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                    }
                } else {
                    var reset = self.states[key] ?? CardState()
                    reset.isSending = false
                    reset.sendingStartedAt = nil
                    self.states[key] = reset
                    self.sendCardChatToGemini(
                        item: item,
                        pageID: pageID,
                        notionURL: notionURL,
                        agent: agent,
                        model: model,
                        snapshot: snapshot,
                        note: note,
                        alreadyAppendedUserBubble: true,
                        chatModel: chatModel,
                        effort: effort,
                        agentPersonaName: agentPersonaName,
                        agentPersonaRole: agentPersonaRole,
                        onCompleted: onCompleted
                    )
                }
            }
            return
        }

        // Smart local fast-path 3: if Alex asks to open the latest HTML or localhost preview in Chrome/browser,
        // open the card's newest live localhost app or HTML preview right away (<1s) without a Brain host session!
        if let previewItem = Self.matchLocalPreviewOpenRequest(
            userMessage: note,
            deliverables: model.deliverables(for: item)
        ) {
            let key = Self.canonicalKey(pageID: pageID, taskID: item.id)
            let tsNow = Self.localNowLabel()
            var st = states[key] ?? CardState()
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-user-\(UUID().uuidString)",
                    kind: .alexDecision(label: "Message", text: note),
                    timestampLabel: tsNow,
                    isOptimistic: true
                )
            )
            st.isSending = true
            st.sendingStartedAt = Date()
            st.sendingStatusText = "Opening \(previewItem.displayLabel)…"
            states[key] = st

            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let reply: String
                    if previewItem.isLocalApp {
                        let openedURL = try await model.liveSessions.openLocalhostPreview(previewItem)
                        reply = "Done. Opened the latest localhost preview (`\(openedURL.absoluteString)`) in your browser."
                    } else {
                        let openedURL = try await model.liveSessions.openDeliverable(previewItem)
                        reply = "Done. Opened `\(openedURL.lastPathComponent)` in your browser."
                    }
                    var cur = self.states[key] ?? CardState()
                    cur.isSending = false
                    cur.sendingStartedAt = nil
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-local-open-\(UUID().uuidString)",
                            kind: .agentMessage(agentName: "TaskBoard", text: reply),
                            timestampLabel: Self.localNowLabel(),
                            isOptimistic: true
                        )
                    )
                    self.states[key] = cur
                    onCompleted?(false, false, "Opened \(previewItem.displayLabel)")
                    if let pageID {
                        _ = try? await V2RevisionService.shared.appendCardChatTurn(
                            pageID: pageID,
                            userNote: note,
                            geminiReply: reply
                        )
                        _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                    }
                } catch {
                    var reset = self.states[key] ?? CardState()
                    reset.isSending = false
                    reset.sendingStartedAt = nil
                    self.states[key] = reset
                    self.sendCardChatToGemini(
                        item: item,
                        pageID: pageID,
                        notionURL: notionURL,
                        agent: agent,
                        model: model,
                        snapshot: snapshot,
                        note: note,
                        alreadyAppendedUserBubble: true,
                        chatModel: chatModel,
                        effort: effort,
                        agentPersonaName: agentPersonaName,
                        agentPersonaRole: agentPersonaRole,
                        onCompleted: onCompleted
                    )
                }
            }
            return
        }

        // Smart local fast-path 4: pure "mark done" / "move to archive" card commands execute immediately locally!
        if let targetStatus = Self.matchLocalStatusActionRequest(userMessage: note) {
            let key = Self.canonicalKey(pageID: pageID, taskID: item.id)
            let tsNow = Self.localNowLabel()
            _ = model.move(id: item.id, to: targetStatus)
            let label = targetStatus == .archived ? "Archived" : "Done"
            let reply = "Done. Moved this task to \(label)."
            var st = states[key] ?? CardState()
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-user-\(UUID().uuidString)",
                    kind: .alexDecision(label: "Message", text: note),
                    timestampLabel: tsNow,
                    isOptimistic: true
                )
            )
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-local-status-\(UUID().uuidString)",
                    kind: .agentMessage(agentName: "TaskBoard", text: reply),
                    timestampLabel: Self.localNowLabel(),
                    isOptimistic: true
                )
            )
            states[key] = st
            onCompleted?(false, false, "Moved to \(label)")
            if let pageID {
                Task { @MainActor [weak self] in
                    _ = try? await V2RevisionService.shared.appendCardChatTurn(
                        pageID: pageID,
                        userNote: note,
                        geminiReply: reply
                    )
                    _ = await self?.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                }
            }
            return
        }

        sendCardChatToGemini(
            item: item,
            pageID: pageID,
            notionURL: notionURL,
            agent: agent,
            model: model,
            snapshot: snapshot,
            note: note,
            alreadyAppendedUserBubble: false,
            chatModel: chatModel,
            effort: effort,
            agentPersonaName: agentPersonaName,
            agentPersonaRole: agentPersonaRole,
            onCompleted: onCompleted
        )
    }

    nonisolated static func matchLocalDeliverableTransferRequest(
        userMessage: String,
        deliverables: [V2DeliverableItem]
    ) -> (item: V2DeliverableItem, openAfter: Bool)? {
        guard !deliverables.isEmpty else { return nil }
        let low = userMessage.lowercased()
        // Only short-circuit pure transfer/open asks (not requests that also ask to edit/render/build or explain something)
        let editCues = [
            "edit", "revise", "re-render", "rerender", "rebuild", "change ", "update ", "fix ", "add ", "create ",
            "write a prompt", "create a prompt", "edit the prompt", "update the prompt", "revise the prompt", "new prompt",
            "tell me ", "explain "
        ]
        if editCues.contains(where: { low.contains($0) }) { return nil }

        let wantsDownloads = low.contains("download")
            || low.contains("my macbook")
            || low.contains("my mac")
            || low.contains("over here")
            || low.contains("move this")
            || low.contains("move the")
            || low.contains("put the zip")
            || low.contains("put this zip")
            || low.contains("get me the zip")
            || low.contains("get the zip")
            || low.contains("send the zip")
            || low.contains("zip to my")
            || low.contains("zip folder")
            || low.contains("save this")
            || low.contains("send me ")
            || low.contains("pull this")
            || low.contains("pull the")
            || low.contains("copy this")
            || low.contains("copy the zip")
            || low.contains("attach it")
        let wantsOpen = low.contains("open ") || low.contains("play ") || low.contains("watch ") || low.contains("play it") || low.contains("open it")
        guard wantsDownloads || wantsOpen else { return nil }

        if low.contains("video") || low.contains(".mp4") || low.contains(".mov") {
            if let vid = bestMatchingDeliverable(in: deliverables.filter(\.isVideo), for: low) {
                return (vid, wantsOpen && !low.contains("download"))
            }
        }
        if low.contains("zip") || low.contains("archive") {
            if let zip = bestMatchingDeliverable(in: deliverables.filter(\.isArchive), for: low) {
                return (zip, false)
            }
        }
        if low.contains("pdf") {
            if let pdf = bestMatchingDeliverable(in: deliverables.filter({ $0.kind == "pdf" }), for: low) {
                return (pdf, wantsOpen && !low.contains("download"))
            }
        }
        if wantsDownloads, let first = bestMatchingDeliverable(in: deliverables.filter(\.isDownloadableFile), for: low) {
            return (first, wantsOpen && !low.contains("download"))
        }
        return nil
    }

    nonisolated static func matchLocalClipboardCopyRequest(
        userMessage: String,
        deliverables: [V2DeliverableItem]
    ) -> V2DeliverableItem? {
        guard !deliverables.isEmpty else { return nil }
        let low = userMessage.lowercased()
        let editCues = ["edit", "revise", "rewrite", "change ", "update ", "fix ", "create ", "write a "]
        if editCues.contains(where: { low.contains($0) }) { return nil }
        let wantsClip = low.contains("clipboard")
            || (low.contains("copy ") && low.contains("prompt"))
        guard wantsClip else { return nil }
        // Do not intercept if the user ALSO asked to move/download a zip or file in the same turn
        if low.contains("zip") || low.contains("download") || low.contains("video") {
            return nil
        }
        let promptDocs = deliverables.filter {
            $0.isReadableMarkdown && $0.shortName.lowercased().contains("prompt")
        }
        return bestMatchingDeliverable(in: promptDocs, for: low)
    }

    nonisolated static func matchLocalPreviewOpenRequest(
        userMessage: String,
        deliverables: [V2DeliverableItem]
    ) -> V2DeliverableItem? {
        guard !deliverables.isEmpty else { return nil }
        let low = userMessage.lowercased()
        let editCues = [
            "edit", "revise", "re-render", "rerender", "rebuild", "change ", "update ", "fix ", "add ",
            "create ", "write ", "remove ", "replace ", "redesign", "rework", "deploy", "publish",
            "chatgpt site", "zip", "download", "clipboard", "video"
        ]
        if editCues.contains(where: { low.contains($0) }) { return nil }
        let openCues = [
            "open the html", "open html", "open in chrome", "in my chrome", "in chrome",
            "open localhost", "open the localhost", "open the preview", "open preview",
            "open the latest", "open up the latest", "open the page", "open the deck",
            "view the preview", "show me the preview", "open it in chrome", "open in browser"
        ]
        guard openCues.contains(where: { low.contains($0) }) else { return nil }

        let localApps = deliverables.filter(\.isLocalApp)
        let htmlPreviews = deliverables.filter(\.isHTMLPreview)
        if low.contains("localhost") {
            return localApps.first(where: { $0.live == true }) ?? localApps.first ?? bestMatchingDeliverable(in: htmlPreviews, for: low)
        }
        if low.contains("html") && !low.contains("latest version") {
            return bestMatchingDeliverable(in: htmlPreviews, for: low) ?? localApps.first(where: { $0.live == true }) ?? localApps.first
        }
        if let liveApp = localApps.first(where: { $0.live == true }) {
            return liveApp
        }
        return bestMatchingDeliverable(in: htmlPreviews, for: low) ?? localApps.first
    }

    nonisolated static func matchLocalStatusActionRequest(userMessage: String) -> TodoStatus? {
        let trimmed = userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 140, !trimmed.contains("?") else { return nil }
        let low = trimmed.lowercased()
        let otherWorkCues = [
            "draft", "email", "slack", "reply", "send ", "message ", "build", "fix ", "update ",
            "edit ", "create ", "check ", "ticket", "notion", "zip", "download", "before ", "after ", "then tell"
        ]
        if otherWorkCues.contains(where: { low.contains($0) }) { return nil }
        let archiveCues = [
            "move it to archive", "move to archive", "move this to archive",
            "archive this task", "archive this card", "archive it", "mark done and archive"
        ]
        if archiveCues.contains(where: { low.contains($0) }) {
            return .archived
        }
        let doneCues = [
            "mark this task as done", "mark this as done", "mark as done", "mark it done",
            "mark done", "close this task", "close this card", "complete this task"
        ]
        if doneCues.contains(where: { low.contains($0) }) {
            return low.contains("archive") ? .archived : .done
        }
        return nil
    }

    private nonisolated static func bestMatchingDeliverable(
        in candidates: [V2DeliverableItem],
        for lowerMessage: String
    ) -> V2DeliverableItem? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let stopWords: Set<String> = [
            "the", "this", "that", "into", "from", "with", "over", "here", "please", "macbook", "mac", "mini",
            "downloads", "download", "folder", "file", "zip", "archive", "video", "move", "put", "send", "get",
            "copy", "clipboard", "open", "play", "attach", "for", "and", "can", "you"
        ]
        let tokens = lowerMessage
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
        guard !tokens.isEmpty else { return candidates[0] }
        var best = candidates[0]
        var bestScore = -1
        for cand in candidates {
            let hay = "\(cand.shortName) \(cand.title) \(cand.relPath)".lowercased()
            let score = tokens.reduce(0) { acc, tok in acc + (hay.contains(tok) ? 1 : 0) }
            if score > bestScore {
                bestScore = score
                best = cand
            }
        }
        return best
    }

    private func sendCardChatToGemini(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent,
        model: V2Model,
        snapshot: V2TaskChatSnapshot,
        note: String,
        alreadyAppendedUserBubble: Bool,
        chatModel: V2ChatModelOption? = nil,
        effort: V2ChatEffortOption? = nil,
        agentPersonaName: String? = nil,
        agentPersonaRole: String? = nil,
        onCompleted: ((_ delegated: Bool, _ hasInlineDraft: Bool, _ toast: String) -> Void)?
    ) {
        let key = Self.canonicalKey(pageID: pageID, taskID: item.id)
        let tsNow = Self.localNowLabel()
        let turnID = UUID().uuidString

        // Persist immediately to disk BEFORE running async Gemini so closing/restarting NEVER drops a message.
        let persisted = PersistedPendingTurn(
            id: turnID,
            key: key,
            pageID: pageID,
            taskID: item.id,
            title: item.title,
            notionURL: notionURL,
            agentName: agent.name,
            agentKind: agent.kind.rawValue,
            userMessage: note,
            createdAt: Date()
        )
        pendingPersistedTurns.append(persisted)
        persistPendingToDisk()

        // ALWAYS show Your message immediately, even if Gemini is mid-reply!
        var st = states[key] ?? CardState()
        if !alreadyAppendedUserBubble {
            st.optimisticEntries.append(
                V2ConversationEntry(
                    id: "card-user-\(turnID)",
                    kind: .alexDecision(label: "Message", text: note),
                    timestampLabel: tsNow,
                    isOptimistic: true
                )
            )
        }

        let turn = QueuedChatTurn(
            turnID: turnID,
            item: item,
            pageID: pageID,
            notionURL: notionURL,
            agent: agent,
            model: model,
            snapshot: snapshot,
            userMessage: note,
            chatModel: chatModel,
            effort: effort,
            agentPersonaName: agentPersonaName,
            agentPersonaRole: agentPersonaRole,
            onCompleted: onCompleted
        )

        // Watchdog: if an in-flight turn has been stuck > 70s without finishing, unstick it cleanly.
        if st.isSending, let started = st.sendingStartedAt, Date().timeIntervalSince(started) > 70 {
            activeTasks[key]?.cancel()
            activeTasks[key] = nil
            st.isSending = false
            st.sendingStartedAt = nil
        }

        if st.isSending {
            // Queue the follow-up turn; it will run automatically right after the in-flight reply finishes.
            st.queuedTurns.append(turn)
            states[key] = st
            return
        }

        let needsLiveTools = V2GeminiChatService.cardChatNeedsLiveTools(note)
        st.isSending = true
        st.sendingStartedAt = Date()
        st.sendingStatusText = needsLiveTools
            ? "Checking Slack, calls & brain…"
            : "Gemini is replying…"
        states[key] = st

        startDrainLoop(key: key, initialTurn: turn)
    }

    private func markPendingTurnsCompleted(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let idSet = Set(ids)
        let before = pendingPersistedTurns.count
        pendingPersistedTurns.removeAll { idSet.contains($0.id) }
        if pendingPersistedTurns.count != before {
            persistPendingToDisk()
        }
    }

    private func loadPendingFromDisk() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard FileManager.default.fileExists(atPath: pendingFileURL.path),
              let data = try? Data(contentsOf: pendingFileURL),
              let decoded = try? dec.decode([PersistedPendingTurn].self, from: data) else {
            pendingPersistedTurns = []
            return
        }
        // Only recover recent messages (last 12 hours) so stale ancient drafts never surprise Alex.
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        pendingPersistedTurns = decoded.filter { $0.createdAt >= cutoff }
    }

    private func persistPendingToDisk() {
        let dir = pendingFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if pendingPersistedTurns.isEmpty {
            try? FileManager.default.removeItem(at: pendingFileURL)
            return
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(pendingPersistedTurns) else { return }
        try? data.write(to: pendingFileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pendingFileURL.path)
    }

    private func evictStaleStatesIfNeeded(preserving activeKey: String) {
        guard states.count > 48 else { return }
        let candidates = states
            .filter { $0.key != activeKey && !$0.value.isSending && $0.value.queuedTurns.isEmpty && $0.value.optimisticEntries.isEmpty }
            .sorted { $0.value.lastUpdatedAt < $1.value.lastUpdatedAt }
        let toDrop = max(0, states.count - 36)
        for (k, _) in candidates.prefix(toDrop) {
            states.removeValue(forKey: k)
        }
    }

    private func startDrainLoop(key: String, initialTurn: QueuedChatTurn) {
        activeTasks[key]?.cancel()
        let runID = UUID()
        activeRunIDs[key] = runID
        evictStaleStatesIfNeeded(preserving: key)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeRunIDs[key] == runID {
                    var fin = self.states[key] ?? CardState()
                    fin.isSending = false
                    fin.sendingStartedAt = nil
                    fin.queuedTurns.removeAll()
                    self.states[key] = fin
                    self.activeTasks[key] = nil
                    self.activeRunIDs[key] = nil
                }
            }

            var nextTurn: QueuedChatTurn? = initialTurn
            var activeBatchIDs: [String] = [initialTurn.turnID]
            while let turn = nextTurn {
                let note = turn.userMessage
                let pageID = turn.pageID
                let item = turn.item
                let notionURL = turn.notionURL
                let agent = turn.agent
                let model = turn.model
                let snapshot = turn.snapshot

                let recentLines = self.recentConversationLines(pageID: pageID, taskID: item.id, limit: 16)
                let needsLiveTools = V2GeminiChatService.cardChatNeedsLiveTools(note)
                let replyingLabel = turn.agentPersonaName ?? (turn.chatModel?.shortLabel ?? "Chief of Staff")
                var pre = self.states[key] ?? CardState()
                pre.isSending = true
                pre.sendingStartedAt = Date()
                pre.sendingStatusText = needsLiveTools
                    ? "\(replyingLabel) is checking Slack, mail & brain…"
                    : "\(replyingLabel) is thinking…"
                self.states[key] = pre

                let turnStart = Date()
                do {
                    let chatResult = try await V2GeminiChatService.shared.sendCardChat(
                        userMessage: note,
                        recentConversation: recentLines,
                        task: snapshot,
                        model: turn.effort == .high ? .deep : .fast,
                        chatModel: turn.chatModel,
                        effort: turn.effort,
                        agentName: turn.agentPersonaName,
                        agentRoleSummary: turn.agentPersonaRole
                    )

                    let elapsedSecs = max(1, Int(Date().timeIntervalSince(turnStart).rounded()))
                    let replyTS = Self.localNowLabel()
                    let delegated = (chatResult.delegateInstruction?.isEmpty == false)
                    let hasInlineDraft = (chatResult.inlineDraftBlock != nil)
                    let authorLabel = turn.agentPersonaName ?? (turn.chatModel?.label ?? "Chief of Staff")

                    var cur = self.states[key] ?? CardState()
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-worked-\(UUID().uuidString)",
                            kind: .systemRow(text: "Worked for \(elapsedSecs)s"),
                            timestampLabel: replyTS,
                            isOptimistic: true
                        )
                    )
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-gemini-\(UUID().uuidString)",
                            kind: .agentMessage(agentName: authorLabel, text: chatResult.combinedConversationText),
                            timestampLabel: replyTS,
                            isOptimistic: true
                        )
                    )
                    if delegated {
                        cur.optimisticEntries.append(
                            V2ConversationEntry(
                                id: "card-delegate-\(UUID().uuidString)",
                                kind: .systemRow(text: "Moved to Agents working · Chief of Staff is executing this now…"),
                                timestampLabel: replyTS,
                                isOptimistic: true
                            )
                        )
                    }
                    self.states[key] = cur

                    var promotedActionToSave: V2ParsedProposedAction? = nil
                    if let delegateInstr = chatResult.delegateInstruction, !delegateInstr.isEmpty {
                        if item.status != .inProgress {
                            _ = model.move(id: item.id, to: .inProgress)
                        }
                        let combinedText = "\(delegateInstr)\n\nOriginal request from Alex: \(note)"
                        V2DecisionOutbox.shared.enqueueDecision(
                            pageID: pageID,
                            taskID: item.id,
                            title: item.title,
                            notionURL: notionURL,
                            decision: .revise,
                            agent: agent,
                            finalText: combinedText,
                            mirrorToNotion: true
                        )
                        self.markPendingTurnsCompleted(activeBatchIDs)
                        turn.onCompleted?(true, hasInlineDraft, "🤖 Moved to Agents working · Chief of Staff is on it")
                    } else if hasInlineDraft {
                        let extracted = V2GeminiChatService.extractInlineDraft(from: chatResult.combinedConversationText)
                        if let inlineDraft = extracted.draft {
                            let existingAction = self.resolvedAction(for: item, pageID: pageID)
                            if Self.shouldPromoteInlineDraftToPrimary(
                                inlineDraft: inlineDraft,
                                existingAction: existingAction,
                                item: item,
                                userMessage: note
                            ) {
                                promotedActionToSave = self.promoteInlineDraft(
                                    inlineDraft,
                                    for: item,
                                    pageID: pageID,
                                    model: model,
                                    persistToNotion: false
                                )
                            }
                        }
                        self.markPendingTurnsCompleted(activeBatchIDs)
                        let toastText = promotedActionToSave != nil
                            ? "Draft updated on Action card & ready below"
                            : "Draft ready to review below"
                        turn.onCompleted?(false, true, toastText)
                    } else {
                        self.markPendingTurnsCompleted(activeBatchIDs)
                        turn.onCompleted?(false, false, "Gemini replied")
                    }

                    // Mirror user message + Gemini reply to Notion (with 1 automatic retry),
                    // sync any promoted draft into `## Proposed action`, and refresh cache.
                    if let pageID {
                        if let promoted = promotedActionToSave {
                            let paragraphs = promoted.renderNotionParagraphs()
                            if !paragraphs.isEmpty {
                                try? await V2RevisionService.shared.saveProposedActionEdits(
                                    pageID: pageID,
                                    newParagraphs: paragraphs
                                )
                                model.pullSinglePageNow(pageID: pageID)
                            }
                        }
                        var savedMsg = try? await V2RevisionService.shared.appendCardChatTurn(
                            pageID: pageID,
                            userNote: note,
                            geminiReply: chatResult.combinedConversationText
                        )
                        if savedMsg == nil {
                            try? await Task.sleep(for: .seconds(1.5))
                            savedMsg = try? await V2RevisionService.shared.appendCardChatTurn(
                                pageID: pageID,
                                userNote: note,
                                geminiReply: chatResult.combinedConversationText
                            )
                        }
                        if let savedMsg {
                            model.revisionStore.recordRequest(pageID: pageID, at: savedMsg.date ?? Date())
                            _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                        } else if promotedActionToSave != nil {
                            _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                        }
                    }
                } catch {
                    // Fallback: always preserve Your request by delivering directly to Chief of Staff via outbox
                    if item.status != .inProgress {
                        _ = model.move(id: item.id, to: .inProgress)
                    }
                    V2DecisionOutbox.shared.enqueueDecision(
                        pageID: pageID,
                        taskID: item.id,
                        title: item.title,
                        notionURL: notionURL,
                        decision: .revise,
                        agent: agent,
                        finalText: note,
                        mirrorToNotion: pageID != nil
                    )
                    self.markPendingTurnsCompleted(activeBatchIDs)
                    var cur = self.states[key] ?? CardState()
                    cur.optimisticEntries.append(
                        V2ConversationEntry(
                            id: "card-fallback-\(UUID().uuidString)",
                            kind: .systemRow(text: "Sent directly to Chief of Staff (Brain host), working on it…"),
                            timestampLabel: Self.localNowLabel(),
                            isOptimistic: true
                        )
                    )
                    self.states[key] = cur
                    turn.onCompleted?(true, false, "Sent to Chief of Staff")

                    if let pageID {
                        _ = try? await V2RevisionService.shared.appendCardChatTurn(
                            pageID: pageID,
                            userNote: note,
                            geminiReply: "Sent directly to Chief of Staff on Brain host to work on this."
                        )
                        _ = await self.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: true)
                    }
                }

                // Drain any follow-up messages Alex sent while Gemini was replying (coalesce multiple rapid messages)
                var after = self.states[key] ?? CardState()
                if after.queuedTurns.isEmpty {
                    after.isSending = false
                    after.sendingStartedAt = nil
                    self.states[key] = after
                    nextTurn = nil
                    activeBatchIDs = []
                } else {
                    let batch = after.queuedTurns
                    after.queuedTurns.removeAll()
                    self.states[key] = after
                    let last = batch.last!
                    let combinedUserMessage = batch.count == 1
                        ? last.userMessage
                        : batch.map(\.userMessage).joined(separator: "\n\n")
                    activeBatchIDs = batch.map(\.turnID)
                    nextTurn = QueuedChatTurn(
                        turnID: last.turnID,
                        item: last.item,
                        pageID: last.pageID,
                        notionURL: last.notionURL,
                        agent: last.agent,
                        model: last.model,
                        snapshot: last.snapshot,
                        userMessage: combinedUserMessage,
                        chatModel: last.chatModel,
                        effort: last.effort,
                        agentPersonaName: last.agentPersonaName,
                        agentPersonaRole: last.agentPersonaRole,
                        onCompleted: last.onCompleted
                    )
                }
            }
        }
        activeTasks[key] = task
    }

    // MARK: - Self-Test

    static func selfTestDraftsAndPersistence() -> [String] {
        var failures: [String] = []
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("taskos-cardchat-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fileURL = tmpDir.appendingPathComponent("pending.json")

        let store1 = V2CardChatStore(pendingFileURL: fileURL)
        let pid = "11111111-2222-3333-4444-555555555508"
        let tid = "11111111-2222-3333-4444-555555555509"
        let multilineMsg = "It's not clear to me. I want to see:\n- the number of prompts tracked\n- examples"
        store1.setDraftText(multilineMsg, pageID: pid, taskID: tid)
        if store1.draftText(pageID: pid.uppercased(), taskID: tid) != multilineMsg {
            failures.append("V2CardChatStore: per-card draft did not survive canonical pageID lookup")
        }
        store1.setDraftText("", pageID: pid, taskID: tid)
        if !store1.draftText(pageID: pid, taskID: tid).isEmpty {
            failures.append("V2CardChatStore: clearing per-card draft failed")
        }

        // Verify persisted pending turn reloads after simulated restart
        let saved = PersistedPendingTurn(
            id: "turn-test-1",
            key: canonicalKey(pageID: pid, taskID: tid),
            pageID: pid,
            taskID: tid,
            title: "Evently",
            notionURL: nil,
            agentName: "Chief of Staff",
            agentKind: "brain",
            userMessage: multilineMsg,
            createdAt: Date()
        )
        store1.pendingPersistedTurns = [saved]
        store1.persistPendingToDisk()

        let store2 = V2CardChatStore(pendingFileURL: fileURL)
        if store2.pendingPersistedTurns.count != 1 || store2.pendingPersistedTurns.first?.userMessage != multilineMsg {
            failures.append("V2CardChatStore: persisted pending turn did not reload after restart")
        }

        // Verify local deliverable fast-path matches pure transfers and skips revision asks
        let vidDeliverable = V2DeliverableItem(
            sid: "s-vid",
            pageID: pid,
            relPath: "deliverables/beacon-care-v5.mp4",
            bundleDir: "deliverables",
            title: "Beacon Care v5 Video",
            kind: "video",
            bytes: 43_000_000,
            updated: "2026-11-25T22:00:00Z"
        )
        if let matched = matchLocalDeliverableTransferRequest(
            userMessage: "Move this video from my Brain host to my downloads",
            deliverables: [vidDeliverable]
        ) {
            if matched.item.shortName != "beacon-care-v5.mp4" || matched.openAfter {
                failures.append("V2CardChatStore: unexpected local video transfer match result")
            }
        } else {
            failures.append("V2CardChatStore: failed to match local video transfer request")
        }
        if matchLocalDeliverableTransferRequest(
            userMessage: "Revise the video CTA and then move it to my downloads",
            deliverables: [vidDeliverable]
        ) != nil {
            failures.append("V2CardChatStore: should not short-circuit revision + transfer request")
        }

        // Verify multi-zip preference and Lovable prompt clipboard fast-path
        let draftsZip = V2DeliverableItem(
            sid: "s-drafts",
            pageID: pid,
            relPath: "deliverables/AcmeStaff-news-v41-drafts.zip",
            bundleDir: "deliverables",
            title: "AcmeStaff News v4.1 Drafts",
            kind: "archive",
            bytes: 11_000_000,
            updated: "2026-11-25T12:55:00Z"
        )
        let lovableZip = V2DeliverableItem(
            sid: "s-lovable",
            pageID: pid,
            relPath: "deliverables/acmestaff-news-lovable-upload.zip",
            bundleDir: "deliverables",
            title: "AcmeStaff News Lovable Upload",
            kind: "archive",
            bytes: 10_150_000,
            updated: "2026-11-26T12:00:00Z"
        )
        let promptDoc = V2DeliverableItem(
            sid: "s-lovable",
            pageID: pid,
            relPath: "deliverables/acmestaff-news-lovable-upload/LOVABLE-PROMPT.md",
            bundleDir: "deliverables/acmestaff-news-lovable-upload",
            title: "Lovable Prompt",
            kind: "document",
            bytes: 7_924,
            updated: "2026-11-26T12:00:00Z"
        )
        if let zipMatch = matchLocalDeliverableTransferRequest(
            userMessage: "please put the zip folder in my downloads so I can attach it to lovable too",
            deliverables: [draftsZip, lovableZip, promptDoc]
        ) {
            if zipMatch.item.shortName != "acmestaff-news-lovable-upload.zip" || zipMatch.openAfter {
                failures.append("V2CardChatStore: failed to prefer lovable zip over older drafts zip (\(zipMatch.item.shortName))")
            }
        } else {
            failures.append("V2CardChatStore: failed to match 'put the zip folder in my downloads'")
        }
        if let clipMatch = matchLocalClipboardCopyRequest(
            userMessage: "copy the prompt to my clipboard",
            deliverables: [draftsZip, lovableZip, promptDoc]
        ) {
            if clipMatch.shortName != "LOVABLE-PROMPT.md" {
                failures.append("V2CardChatStore: unexpected clipboard prompt match (\(clipMatch.shortName))")
            }
        } else {
            failures.append("V2CardChatStore: failed to match local clipboard prompt copy request")
        }

        // Verify HTML/localhost preview open fast-path and mark done/archive fast-path
        let liveLocalhost = V2DeliverableItem(
            sid: "s-beacon-live",
            pageID: pid,
            relPath: "local-preview.json",
            bundleDir: "",
            title: "Beacon Care Comparison",
            kind: "local_app",
            bytes: 0,
            updated: "2026-11-26T11:00:00Z",
            url: "http://localhost:3014/",
            host: "brainhost",
            port: 3014,
            route: "/",
            repo: "preview",
            live: true
        )
        let htmlPreview = V2DeliverableItem(
            sid: "s-beacon-live",
            pageID: pid,
            relPath: "preview/index.html",
            bundleDir: "preview",
            title: "Beacon Care Preview",
            kind: "html_preview",
            bytes: 42_000,
            updated: "2026-11-26T11:00:00Z"
        )
        if matchLocalPreviewOpenRequest(
            userMessage: "open up the latest version you built in my Chrome",
            deliverables: [liveLocalhost, htmlPreview]
        )?.port != 3014 {
            failures.append("V2CardChatStore: failed to prefer live localhost preview for 'open up the latest version'")
        }
        if matchLocalPreviewOpenRequest(
            userMessage: "open the HTML in Chrome",
            deliverables: [liveLocalhost, htmlPreview]
        )?.relPath != "preview/index.html" {
            failures.append("V2CardChatStore: failed to open HTML preview for 'open the HTML in Chrome'")
        }
        if matchLocalPreviewOpenRequest(
            userMessage: "fix the white table background and open in Chrome",
            deliverables: [liveLocalhost, htmlPreview]
        ) != nil {
            failures.append("V2CardChatStore: should not short-circuit edit + open request")
        }
        if matchLocalStatusActionRequest(userMessage: "mark this task as done and move it to archive") != .archived {
            failures.append("V2CardChatStore: failed to match archive fast-path")
        }
        if matchLocalStatusActionRequest(userMessage: "mark this task as done") != .done {
            failures.append("V2CardChatStore: failed to match mark-done fast-path")
        }
        if matchLocalStatusActionRequest(userMessage: "send Taylor a reply and mark this task as done") != nil {
            failures.append("V2CardChatStore: should not short-circuit send+done request")
        }
        return failures
    }

    // MARK: - Helpers

    nonisolated static func entryFingerprint(_ entry: V2ConversationEntry) -> String {
        switch entry.kind {
        case let .alexDecision(_, text):
            return "f:" + normalizedPrefix(text, maxLen: 160)
        case let .agentMessage(agentName, text):
            return "a:\(agentName.lowercased()):" + normalizedPrefix(text, maxLen: 120)
        case let .systemRow(text):
            return "s:" + normalizedPrefix(text, maxLen: 120)
        case let .agentQuestion(q):
            return "q:\(q.id.lowercased())"
        }
    }

    private nonisolated static func normalizedPrefix(_ text: String, maxLen: Int) -> String {
        let collapsed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return String(collapsed.prefix(maxLen))
    }

    private static let localNowFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'Local'"
        return OSAllocatedUnfairLock(initialState: formatter)
    }()

    private static func localNowLabel() -> String {
        localNowFormatterLock.withLock { $0.string(from: Date()) }
    }
}
#endif
