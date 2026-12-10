#if os(macOS)
import AppKit
import Shared
import SwiftUI

/// Full in-window task detail overlay with dimmed backdrop, Tinder-style left/right
/// navigation + trackpad swipe, editable draft cards, decision routing back to the
/// originating agent, and a Grok-style Notion revision & decision chat thread.
@MainActor
struct V2DetailOverlay: View {
    let items: [TodoItem]
    @Binding var currentItemID: String
    @Binding var navDirection: V2NavDirection
    let model: V2Model
    let priorities: [String: TodoPriority]
    var isExternalModalPresented: Bool = false
    let onMarkDone: (TodoItem) -> Void
    var onArchive: ((TodoItem) -> Void)? = nil
    let onClose: () -> Void

    @State private var navigator = V2SwipeNavigator()
    @State private var lastKnownIndex: Int = 0

    // Page inspection, thread & origin agent state
    @State private var messages: [V2RevisionMessage] = []
    @State private var bodySourceAgent: String?
    @State private var bodySession: V2AgentSessionInfo?
    @State private var bodyMentionsAlexBrain = false
    @State private var inspectedRawProposedAction: String?
    @State private var loadingThread = false
    @State private var threadError: String?
    @State private var activityHistoryExpanded = false

    // Editable draft state
    @State private var draftAction: V2ParsedProposedAction?
    @State private var savedAction: V2ParsedProposedAction?
    @State private var userEditedRecipients = false
    @State private var savingEdits = false
    @State private var submittingDecision = false
    @State private var feedbackPill: V2FeedbackPillState?

    // Typed action confirmation sheets & decision answer state
    @State private var stripeConfirmation: V2StripeConfirmationRequest?
    @State private var multiStepConfirmation: V2MultiStepConfirmationRequest?
    @State private var decisionAnswerText = ""
    @State private var liveStatus: V2LiveCardStatus = .empty
    @State private var optimisticAnswers: [String: String] = [:]
    @State private var optimisticQueued = false
    @State private var optimisticConversationEntries: [V2ConversationEntry] = []
    @State private var inlineDraftOverrides: [String: V2InlineChatDraft] = [:]
    @State private var awaitingAgentReplyUntil: Date? = nil
    @State private var fastPollUntil: Date? = nil
    @State private var awaitingAgentName: String? = nil
    @State private var awaitingBaselineAgentMessageCount: Int = 0
    @State private var pendingAgentQuestionConfirm: V2AgentQuestionConfirmPending?
    @State private var submittingQuestionAnswer = false
    @State private var pendingSlackSend: V2SlackSendPending?
    @State private var sendingSlack = false
    @State private var slackSendError: String?
    @State private var slackReceipt: V2SlackSentReceipt?

    // Direct Gmail / Outlook sending state (v1 parity + Microsoft 365)
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var gmailAccount: String?
    @AppStorage(OutlookSender.connectedKey, store: OutlookSender.preferences) private var outlookAccount: String?
    @State private var directSend = V2DirectSendController()

    // Revision composer state
    @State private var sendingRevision = false
    @State private var composerFocused = false
    @State private var composerFocusNonce = 0
    @State private var composerHeight: CGFloat = 34
    @State private var copiedChatEntryID: String? = nil
    @State private var chatTaggedAgent: V2AgentPickerOption? = nil
    @State private var chatTaggedTask: V2TaggedTaskRef? = nil
    @State private var chatTaggedClient: String? = nil
    @State private var showChatAgentPicker = false
    @State private var showChatContextPicker = false
    @State private var toastMessage: String?
    @State private var selectedTab: V2TaskPaneTab = .action

    private var currentIndex: Int? {
        items.firstIndex { $0.id == currentItemID }
    }

    private var currentItem: TodoItem? {
        if let idx = currentIndex { return items[idx] }
        guard !currentItemID.isEmpty else { return nil }
        if let fallback = model.items.first(where: { $0.id == currentItemID }), fallback.status != .done {
            return fallback
        }
        return items.first
    }

    private var isDraftDirty: Bool {
        draftAction != savedAction
    }

    private var canGoPrevious: Bool {
        if let idx = currentIndex { return idx > 0 }
        return !items.isEmpty && lastKnownIndex > 0
    }

    private var canGoNext: Bool {
        if let idx = currentIndex { return idx + 1 < items.count }
        return !items.isEmpty && lastKnownIndex < items.count
    }

    private func resolvedOriginAgent(for item: TodoItem) -> V2OriginAgent {
        V2OriginAgent.resolve(
            item: item,
            sessionLink: model.sessionLink(for: item),
            bodySourceAgent: bodySourceAgent,
            bodySession: bodySession,
            bodyMentionsAlexBrain: bodyMentionsAlexBrain
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let totalHeight = proxy.size.height
            let arrowSize: CGFloat = 44
            let arrowGap: CGFloat = 14
            let outerHorizontalMargin: CGFloat = 18
            let reservedHorizontal = 2 * (outerHorizontalMargin + arrowSize + arrowGap)
            let cardWidth = min(1140, max(580, totalWidth - reservedHorizontal))
            let verticalMargin: CGFloat = 24
            let cardHeight = max(440, totalHeight - verticalMargin * 2)

            ZStack {
                // Dimmed backdrop covering the whole window (sidebar + board + right pane).
                // When an editable text input is focused, tapping outside first resigns focus
                // instead of abruptly closing the card while Alex is typing/editing feedback.
                V2Theme.modalBackdrop
                    .frame(width: totalWidth, height: totalHeight)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if composerFocused || V2SwipeNavigator.isEditableTextInputFocused(in: NSApp.keyWindow) {
                            clearTextFocus()
                        } else {
                            onClose()
                        }
                    }

                if let item = currentItem {
                    HStack(alignment: .center, spacing: arrowGap) {
                        V2IconCircleButton(
                            systemImage: "chevron.left",
                            size: arrowSize,
                            iconSize: 17,
                            disabled: !canGoPrevious,
                            helpText: "Previous task (←)"
                        ) {
                            goPrevious()
                        }
                        .zIndex(2)

                        ZStack {
                            detailCard(for: item, cardWidth: cardWidth)
                                .id(item.id)
                                .background {
                                    // Swallow stray clicks on empty margins inside the card WITHOUT wrapping
                                    // child buttons, TextFields, or NSTextViews in a competing SwiftUI TapGesture.
                                    Color.clear
                                        .contentShape(RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous))
                                        .onTapGesture {}
                                }
                                .offset(x: navigator.dragOffset)
                                .rotationEffect(navigator.dragRotation)
                                .transition(cardTransition)
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .zIndex(1)

                        V2IconCircleButton(
                            systemImage: "chevron.right",
                            size: arrowSize,
                            iconSize: 17,
                            disabled: !canGoNext,
                            helpText: "Next task (→)"
                        ) {
                            goNext()
                        }
                        .zIndex(2)
                    }
                    .position(x: totalWidth / 2, y: totalHeight / 2)
                }
            }
            .frame(width: totalWidth, height: totalHeight)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            if let toastMessage {
                toastPill(toastMessage)
                    .padding(.top, 18)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear {
            if let idx = currentIndex { lastKnownIndex = idx }
            if let item = currentItem {
                resetItemState(for: item)
                V2Perf.shared.markDetailContentShown(taskID: item.id)
            }
            clearTextFocus()
            syncNavigatorCallbacks()
            navigator.start()
        }
        .onDisappear {
            navigator.stop()
        }
        .onChange(of: items.map(\.id)) {
            if let idx = currentIndex { lastKnownIndex = idx }
            syncNavigatorCallbacks()
        }
        .onChange(of: currentItemID) {
            if let idx = currentIndex { lastKnownIndex = idx }
            if let item = currentItem {
                resetItemState(for: item)
                V2Perf.shared.markDetailContentShown(taskID: item.id)
            }
            clearTextFocus()
            syncNavigatorCallbacks()
        }
        .onChange(of: isExternalModalPresented) {
            syncNavigatorCallbacks()
        }
        .onChange(of: chatStore.resolvedDraftFingerprint(
            for: currentItem,
            pageID: currentItem.flatMap { model.notionPageID(for: $0) }
        )) { _, _ in
            guard let item = currentItem, !isDraftDirty else { return }
            let pageID = model.notionPageID(for: item)
            if let resolved = chatStore.resolvedAction(for: item, pageID: pageID, fallbackRaw: inspectedRawProposedAction) {
                draftAction = resolved
                savedAction = resolved
            }
        }
        .task(id: currentItem?.id) {
            // Defer Notion inspection until after the first frame renders so detail open feels instant
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            await pollPageInspectionLoop(for: currentItem)
        }
        .task(id: gmailLoadKey) {
            // Defer Gmail resolution until after the first frame renders
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            await loadGmailStateForCurrentItem()
        }
        .sheet(item: Binding(
            get: { directSend.confirmation },
            set: { newValue in
                if newValue == nil { directSend.dismissConfirmation() }
            }
        )) { review in
            V2EmailConfirmationSheet(
                review: review,
                sending: directSend.sending,
                errorMessage: directSend.sendError,
                onCancel: { directSend.dismissConfirmation() },
                onConfirm: {
                    confirmDirectEmailSend(review)
                }
            )
            .interactiveDismissDisabled(directSend.sending)
        }
        .sheet(item: $stripeConfirmation) { request in
            V2StripeConfirmationSheet(
                request: request,
                busy: submittingDecision,
                onCancel: { stripeConfirmation = nil },
                onConfirm: {
                    if let item = currentItem {
                        let pageID = model.notionPageID(for: item)
                        let notionURL = model.notionPageURL(for: item)?.absoluteString
                        let agent = resolvedOriginAgent(for: item)
                        let stepOverride: String? = request.isSingleStepOnly
                            ? "Approved step \(request.step.index) only: \(request.step.title)"
                            : nil
                        stripeConfirmation = nil
                        handleHandBack(
                            item: item,
                            pageID: pageID,
                            notionURL: notionURL,
                            agent: agent,
                            overrideFinalText: stepOverride
                        )
                    } else {
                        stripeConfirmation = nil
                    }
                }
            )
            .interactiveDismissDisabled(submittingDecision)
        }
        .sheet(item: $multiStepConfirmation) { request in
            V2MultiStepConfirmationSheet(
                request: request,
                busy: submittingDecision,
                onCancel: { multiStepConfirmation = nil },
                onConfirm: {
                    if let item = currentItem {
                        let pageID = model.notionPageID(for: item)
                        let notionURL = model.notionPageURL(for: item)?.absoluteString
                        let agent = resolvedOriginAgent(for: item)
                        multiStepConfirmation = nil
                        handleHandBack(
                            item: item,
                            pageID: pageID,
                            notionURL: notionURL,
                            agent: agent
                        )
                    } else {
                        multiStepConfirmation = nil
                    }
                }
            )
            .interactiveDismissDisabled(submittingDecision)
        }
        .sheet(item: $pendingAgentQuestionConfirm) { pending in
            let agentName = currentItem.map { resolvedOriginAgent(for: $0).name } ?? "agent"
            V2AgentQuestionConfirmSheet(
                pending: pending,
                agentName: agentName,
                submitting: submittingQuestionAnswer,
                onCancel: { pendingAgentQuestionConfirm = nil },
                onConfirm: {
                    confirmAgentQuestionAnswer(pending)
                }
            )
            .interactiveDismissDisabled(submittingQuestionAnswer)
        }
        .sheet(item: $pendingSlackSend) { pending in
            V2SlackSendConfirmationSheet(
                pending: pending,
                sending: sendingSlack,
                errorMessage: slackSendError,
                onCancel: {
                    pendingSlackSend = nil
                    slackSendError = nil
                },
                onConfirm: {
                    confirmDirectSlackSend(pending)
                }
            )
            .interactiveDismissDisabled(sendingSlack)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard let item = currentItem, let pageID = model.notionPageID(for: item) else { return }
            Task {
                await loadPageInspection(item: item, pageID: pageID, showSpinner: false, forceRefresh: true)
            }
        }
        .sheet(isPresented: Binding(
            get: { directSend.showGmailSettings },
            set: { directSend.showGmailSettings = $0 }
        )) {
            V2GmailSettingsSheet {
                directSend.showGmailSettings = false
                directSend.retryGmail(for: currentItem?.id)
            }
        }
    }

    private var isCurrentDraftEmail: Bool {
        if case .email = draftAction?.kind { return true }
        return false
    }

    private var gmailLoadKey: V2GmailLoadKey {
        V2GmailLoadKey(
            itemID: currentItem?.id,
            account: gmailAccount,
            outlookAccount: outlookAccount,
            attempt: directSend.loadAttempt,
            isEmailDraft: isCurrentDraftEmail
        )
    }

    private func resetItemState(for item: TodoItem) {
        let pageID = model.notionPageID(for: item)
        let parsed = chatStore.resolvedAction(for: item, pageID: pageID) ?? V2DraftParser.parse(item: item)
        draftAction = parsed
        savedAction = parsed
        userEditedRecipients = false
        directSend.reset(for: item)
        decisionAnswerText = ""
        stripeConfirmation = nil
        multiStepConfirmation = nil
        liveStatus = .empty
        optimisticAnswers = [:]
        optimisticQueued = false
        optimisticConversationEntries = []
        inlineDraftOverrides = [:]
        awaitingAgentReplyUntil = nil
        fastPollUntil = nil
        awaitingAgentName = nil
        awaitingBaselineAgentMessageCount = 0
        pendingAgentQuestionConfirm = nil
        submittingQuestionAnswer = false
        pendingSlackSend = nil
        sendingSlack = false
        slackSendError = nil
        slackReceipt = nil
        messages = []
        bodySourceAgent = nil
        bodySession = nil
        bodyMentionsAlexBrain = false
        inspectedRawProposedAction = nil
        loadingThread = false
        threadError = nil
        activityHistoryExpanded = false
        feedbackPill = nil
        savingEdits = false
        submittingDecision = false
        sendingRevision = false
        composerHeight = 34
        copiedChatEntryID = nil
        showChatAgentPicker = false
        showChatContextPicker = false
        chatTaggedAgent = nil
        chatTaggedTask = nil
        chatTaggedClient = nil
        selectedTab = .action
    }

    private var cardTransition: AnyTransition {
        let insertionEdge: Edge = navDirection == .next ? .trailing : .leading
        let removalEdge: Edge = navDirection == .next ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: removalEdge).combined(with: .opacity)
        )
    }

    private func detailCard(for item: TodoItem, cardWidth: CGFloat) -> some View {
        let notionPageID = model.notionPageID(for: item)
        let notionURL = model.notionPageURL(for: item)
        let isRevision = model.isRevisionRequested(for: item)
        let kind = model.kind(for: item)
        let priority = priorities[item.id] ?? item.priority
        let originAgent = resolvedOriginAgent(for: item)
        let classification = V2ActionClassifier.classify(
            item: item,
            record: model.records[item.id],
            parsed: draftAction,
            rawText: inspectedRawProposedAction,
            agentName: originAgent.name,
            messages: messages,
            sentReceipt: directSend.effectiveReceipt(for: item)
        )

        return VStack(spacing: 0) {
            // Top bar: position pill, status menu, Mark done, close
            HStack(spacing: 12) {
                if let idx = currentIndex, !items.isEmpty {
                    Text("\(idx + 1) of \(items.count)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(V2Theme.textSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                }

                V2StatusMenu(current: item.status) { nextStatus in
                    if nextStatus == .done {
                        onMarkDone(item)
                    } else {
                        _ = model.move(id: item.id, to: nextStatus)
                    }
                }

                if isRevision {
                    V2StyledChip(
                        text: "Changes requested",
                        tint: V2Theme.revisionOrange,
                        style: .outline
                    )
                }

                Spacer()

                V2SecondaryButton(
                    title: "Ask Chief",
                    systemImage: "sparkles",
                    compact: true
                ) {
                    var info: [String: Any] = [V2ChiefNotificationKey.title: item.title]
                    if let notionPageID {
                        info[V2ChiefNotificationKey.pageID] = notionPageID
                    }
                    NotificationCenter.default.post(name: .v2ShowChief, object: nil, userInfo: info)
                }
                .help("Ask Chief of Staff about this task")

                let recommendsArchive: Bool = {
                    if case .archive = classification.primaryCTA { return true }
                    return false
                }()

                if item.status != .done {
                    if recommendsArchive {
                        V2SecondaryButton(title: "Mark done", systemImage: "checkmark", compact: true) {
                            onMarkDone(item)
                        }
                        .help("Mark done and open the next task (⌘D)")
                    } else {
                        V2PrimaryButton(title: "Mark done", systemImage: "checkmark") {
                            onMarkDone(item)
                        }
                        .help("Mark done and open the next task (⌘D)")
                    }
                } else {
                    V2StyledChip(text: "Done", tint: V2Theme.doneGreen, style: .outline)
                }

                if item.status != .done && item.status != .archived {
                    let remindShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
                    Menu {
                        Section("Move to Follow-ups & remind me") {
                            ForEach(V2FollowUpPreset.allCases) { preset in
                                let lbl = V2FollowUpPreset.shortDisplayLabel(preset.targetDate())
                                Button("\(preset.label) (\(lbl))") {
                                    let res = withAnimation(V2Theme.snappy) {
                                        model.scheduleFollowUp(item, preset: preset)
                                    }
                                    if res.ok {
                                        showToast("Moved to Follow-ups · Remind \(res.dateLabel)")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bell")
                                .font(.system(size: 11, weight: .medium))
                            Text("Follow-up")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(V2Theme.textSecondary)
                        .frame(height: 30)
                        .padding(.horizontal, 10)
                        .background(V2Theme.surface, in: remindShape)
                        .overlay(remindShape.strokeBorder(V2Theme.border, lineWidth: 1))
                        .contentShape(remindShape)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Park in Follow-ups and resurface automatically on reminder date")
                }

                if item.status != .backlog && item.status != .done && item.status != .archived {
                    V2SecondaryButton(title: "Backlog", systemImage: "tray.full", compact: true) {
                        withAnimation(V2Theme.snappy) {
                            _ = model.move(id: item.id, to: .backlog)
                        }
                        showToast("Moved to Backlog")
                    }
                    .help("Park this task in Backlog without archiving")
                }

                if item.status != .archived {
                    if recommendsArchive {
                        V2PrimaryButton(title: "Archive", systemImage: "archivebox.fill") {
                            if let onArchive {
                                onArchive(item)
                            } else {
                                _ = model.archive(item)
                                onClose()
                            }
                        }
                        .help("Recommended: archive this task and advance to the next one")
                    } else {
                        V2SecondaryButton(title: "Archive", systemImage: "archivebox", compact: true) {
                            if let onArchive {
                                onArchive(item)
                            } else {
                                _ = model.archive(item)
                                onClose()
                            }
                        }
                        .help("Archive this task")
                    }
                }

                V2TopBarIconButton(systemImage: "xmark", size: 30, iconSize: 12.5, helpText: "Close (Esc)") {
                    onClose()
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 13)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            let sharedEntries = unifiedConversationEntries(for: item)
            let sharedSending = chatStore.isSending(pageID: notionPageID, taskID: item.id)
            let cardDeliverables = model.deliverables(for: item)
            let partitionedDeliverables = V2DeliverablesSection.partitionLatestAndArchived(cardDeliverables)
            let latestDeliverables = partitionedDeliverables.latest
            let proposalSummary = V2ProposalSummaryExtractor.extract(
                item: item,
                parsed: draftAction,
                classification: classification,
                reviewItem: model.reviewItem(for: item),
                deliverables: cardDeliverables
            )
            let hasWorkProposal = proposalSummary.isProactiveOrResearch && proposalSummary.hasWorkContent
            let workTabCount = latestDeliverables.count + (hasWorkProposal && latestDeliverables.isEmpty ? 1 : 0)
            let notesText = item.notes.map(TaskDetailText.sanitize).map({ V2PlainText.humanize($0, agentName: originAgent.name) }) ?? ""
            let activeSession = model.liveSession(for: item)
            let showingReviewCard = activeSession == nil
                && model.reviewItem(for: item) != nil
                && model.effectiveStatus(for: item) == .agentReview
            let clientText = item.client?.trimmingCharacters(in: .whitespacesAndNewlines)
            let personText = model.person(for: item)?.trimmingCharacters(in: .whitespacesAndNewlines)

            // Pinned Midnight Header + 4-Tab Bar (stays fixed above scroll so Chat & other tabs always start cleanly at top)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        V2SourceIconView(SourceIcon(item: item), size: 13.5)
                        Text((clientText?.isEmpty == false ? clientText! : item.displayOrigin.label))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        if let personText, !personText.isEmpty,
                           personText.caseInsensitiveCompare(clientText ?? "") != .orderedSame {
                            Text(personText)
                                .font(.system(size: 13, weight: .regular))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 5) {
                            V2AgentAvatarView(agentName: originAgent.name, size: 18)
                            Text(V2PlainText.friendlyAgentName(originAgent.name))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        .help(sourceAgentHelpText(originAgent))
                    }

                    Text(V2PlainText.humanize(item.title))
                        .font(.system(size: 20, weight: .semibold))
                        .tracking(-0.25)
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    V2FlowLayout(spacing: 6, lineSpacing: 6) {
                        V2StyledChip(
                            text: kind.label,
                            tint: V2Theme.textSecondary,
                            style: .outline,
                            muted: true
                        )
                        V2PriorityPill(priority: priority)
                        if let assigned = V2Assignment.parse(item: item, rawProposedAction: inspectedRawProposedAction) {
                            V2StyledChip(
                                text: V2PlainText.humanizeAssignment(agent: assigned.agent, engine: nil),
                                tint: V2Theme.focusBlue,
                                style: .outline
                            )
                        }
                        if let due = V2TextHelpers.dueDisplay(item) {
                            V2StyledChip(
                                text: "Due \(due.label)",
                                tint: due.isOverdue ? V2Theme.overdueRed : V2Theme.textSecondary,
                                style: .outline,
                                muted: !due.isOverdue
                            )
                        }
                        if draftAction?.kind.isMessageDraft == true || V2ActionParseCache.shared.hasMessageDraft(for: item) {
                            V2StyledChip(
                                text: "Draft ready",
                                tint: V2Theme.focusBlue,
                                style: .outline
                            )
                        }
                        if let pickedUp = V2TextHelpers.firstPickedUpLabel(item: item, record: model.records[item.id]) {
                            V2StyledChip(
                                text: "Added \(pickedUp)",
                                tint: V2Theme.textSecondary,
                                style: .outline,
                                muted: true
                            )
                        }
                    }
                }

                V2UnderlineTabBar(
                    items: [
                        .init(tab: .action, title: V2TaskPaneTab.action.label),
                        .init(tab: .work, title: V2TaskPaneTab.work.label, count: workTabCount == 0 ? nil : workTabCount),
                        .init(tab: .conversation, title: V2TaskPaneTab.conversation.label, count: sharedEntries.isEmpty ? nil : sharedEntries.count),
                        .init(tab: .details, title: V2TaskPaneTab.details.label)
                    ],
                    selection: $selectedTab,
                    showBottomDivider: false
                )
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Main scrollable tab body (starts cleanly at top on every tab switch; clipped so cards never touch borders)
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 16) {
                        Color.clear
                            .frame(height: 0)
                            .id("detail-tab-top")

                        switch selectedTab {
                        case .action:
                            let agentSignalForRail: V2AgentCardSignal? = {
                                guard activeSession == nil,
                                      let signal = model.agentSignal(for: item),
                                      !(showingReviewCard && signal.notificationKind == .movedToReview) else {
                                    return nil
                                }
                                return signal
                            }()
                            let reconcileForRail = model.reconcileHighlight(for: item)
                            let twoCol = cardWidth >= 680
                            let railWidth = min(365, max(280, floor(cardWidth * 0.34)))

                            V2EditableProposedActionSection(
                                item: item,
                                draftAction: $draftAction,
                                classification: classification,
                                decisionAnswerText: $decisionAnswerText,
                                isDirty: isDraftDirty,
                                hasNotionPage: notionPageID != nil,
                                notionPageID: notionPageID,
                                originAgent: originAgent,
                                gmailAccount: gmailAccount,
                                directSend: directSend,
                                isSavingEdits: savingEdits,
                                isSubmittingDecision: submittingDecision,
                                feedbackPill: feedbackPill,
                                onSaveEdits: {
                                    if let pageID = notionPageID {
                                        saveDraftEdits(itemID: item.id, pageID: pageID)
                                    }
                                },
                                onDirectSendEmail: {
                                    if case let .email(emailDraft) = draftAction?.kind {
                                        directSend.prepare(
                                            item: item,
                                            draft: emailDraft,
                                            gmailAccount: gmailAccount,
                                            model: model
                                        )
                                    }
                                },
                                onHandBack: {
                                    handleHandBack(
                                        item: item,
                                        pageID: notionPageID,
                                        notionURL: notionURL?.absoluteString,
                                        agent: originAgent
                                    )
                                },
                                onRequestStripeConfirm: { step in
                                    let details = step.stripeDetails
                                        ?? classification.combinedStripeDetails
                                        ?? V2ActionClassifier.extractStripeDetails(from: step.title + " " + step.detail)
                                    stripeConfirmation = V2StripeConfirmationRequest(
                                        step: step,
                                        details: details,
                                        agentName: originAgent.name,
                                        isSingleStepOnly: false
                                    )
                                },
                                onRequestMultiStepConfirm: { steps in
                                    multiStepConfirmation = V2MultiStepConfirmationRequest(
                                        steps: steps,
                                        agentName: originAgent.name,
                                        combinedStripeDetails: classification.combinedStripeDetails
                                    )
                                },
                                onApproveSingleStep: { step in
                                    if step.type == .stripeAction {
                                        let details = step.stripeDetails
                                            ?? V2ActionClassifier.extractStripeDetails(from: step.title + " " + step.detail)
                                        stripeConfirmation = V2StripeConfirmationRequest(
                                            step: step,
                                            details: details,
                                            agentName: originAgent.name,
                                            isSingleStepOnly: true
                                        )
                                    } else {
                                        let stepText = "Approved step \(step.index) only: \(step.title)"
                                            + (step.detail.isEmpty ? "" : "\n\(step.detail)")
                                        handleHandBack(
                                            item: item,
                                            pageID: notionPageID,
                                            notionURL: notionURL?.absoluteString,
                                            agent: originAgent,
                                            overrideFinalText: stepText
                                        )
                                    }
                                },
                                onSendDecisionAnswer: { answer in
                                    handleSendDecisionAnswer(
                                        answer: answer,
                                        item: item,
                                        pageID: notionPageID,
                                        notionURL: notionURL?.absoluteString,
                                        agent: originAgent
                                    )
                                },
                                onChooseChannel: { chosen in
                                    chatStore.clearPromotedAction(pageID: notionPageID, taskID: item.id)
                                    V2ChannelChoiceStore.setChoice(chosen, for: item.id)
                                    let reparsed = V2DraftParser.parse(item: item, overrideRaw: inspectedRawProposedAction)
                                    draftAction = reparsed
                                    savedAction = reparsed
                                    if chosen == .email {
                                        directSend.retryGmail(for: item.id)
                                    }
                                    showToast(chosen == .slack ? "Switched to Slack" : "Switched to email")
                                },
                                onMarkDone: {
                                    onMarkDone(item)
                                },
                                onArchive: {
                                    if let onArchive {
                                        onArchive(item)
                                    } else {
                                        _ = model.archive(item)
                                        onClose()
                                    }
                                },
                                onOpenGmailSettings: {
                                    directSend.showGmailSettings = true
                                },
                                onRetryGmail: {
                                    directSend.retryGmail(for: item.id)
                                },
                                onRevise: {
                                    focusRevisionComposer(scrollProxy: scrollProxy)
                                },
                                onDiscard: {
                                    handleDiscard(
                                        item: item,
                                        pageID: notionPageID,
                                        notionURL: notionURL?.absoluteString,
                                        agent: originAgent
                                    )
                                },
                                onCopied: { toast in
                                    showToast(toast)
                                },
                                onRecipientEdited: {
                                    userEditedRecipients = true
                                    directSend.clearAutoFillMarker()
                                },
                                liveStatus: liveStatus,
                                optimisticAnswers: optimisticAnswers,
                                slackReceipt: slackReceipt,
                                slackSendError: slackSendError,
                                approvedAt: V2ConnectionsHelper.parseNotionWatermark(model.records[item.id]?.approvedAt),
                                onSelectAgentQuestionOption: { question, option in
                                    pendingAgentQuestionConfirm = V2AgentQuestionConfirmPending(question: question, option: option)
                                },
                                onRequestDirectSlackSend: { draft, workspace in
                                    slackSendError = nil
                                    pendingSlackSend = V2SlackSendPending(draft: draft, workspace: workspace, targetItem: item)
                                },
                                onOpenSlackConnections: {
                                    NotificationCenter.default.post(name: .v2ShowConnectionsSlack, object: nil)
                                },
                                optimisticQueued: optimisticQueued,
                                onRetryHandoff: {
                                    handleRetryHandoff(
                                        item: item,
                                        pageID: notionPageID,
                                        notionURL: notionURL?.absoluteString,
                                        agent: originAgent
                                    )
                                },
                                onAskForProposal: { reviseText in
                                    handleAskForProposal(
                                        item: item,
                                        pageID: notionPageID,
                                        notionURL: notionURL?.absoluteString,
                                        agent: originAgent,
                                        reviseText: reviseText
                                    )
                                },
                                twoColumnEnabled: twoCol,
                                sideRailWidth: railWidth,
                                sideRailTop: {
                                    // Direct HTML / Localhost / Work preview CTA card
                                    if !latestDeliverables.isEmpty || hasWorkProposal {
                                        V2ActionPreviewQuickCard(
                                            itemID: item.id,
                                            latestDeliverables: latestDeliverables,
                                            proposalSummary: proposalSummary,
                                            hasWorkProposal: hasWorkProposal,
                                            onOpenWorkTab: {
                                                withAnimation(V2Theme.snappy) {
                                                    selectedTab = .work
                                                }
                                            },
                                            onToast: { showToast($0) }
                                        )
                                    }

                                    // Colored live activity / review summary / signal / reconcile banners
                                    if let activeSession {
                                        V2LiveAgentActivityPanel(session: activeSession, compact: twoCol)
                                    } else if let reviewItem = model.reviewItem(for: item), showingReviewCard {
                                        V2AgentReviewSummaryCard(review: reviewItem, compact: twoCol)
                                    }

                                    if let signal = agentSignalForRail {
                                        V2AgentSignalBanner(
                                            signal: signal,
                                            compact: twoCol,
                                            isRetrying: model.isRetryingAgent(for: item),
                                            onRetry: signal.notificationKind == .stuck ? {
                                                model.retryStuckAgent(for: item) { ok, message in
                                                    showToast(ok ? message : "Retry failed: \(message)")
                                                }
                                            } : nil,
                                            onDismiss: {
                                                withAnimation(V2Theme.snappy) {
                                                    model.dismissAgentSignal(for: item)
                                                }
                                            }
                                        )
                                    }

                                    if let highlight = reconcileForRail {
                                        V2ReconcileHighlightBanner(highlight: highlight, compact: twoCol) {
                                            withAnimation(V2Theme.snappy) {
                                                model.dismissReconcileHighlight(for: item)
                                            }
                                        }
                                    }
                                },
                                sideRailBottom: {
                                    V2ActionTaskContextCard(
                                        item: item,
                                        person: personText,
                                        kind: kind,
                                        originAgent: originAgent,
                                        notesText: notesText,
                                        sourceContext: V2SourceContext.resolve(
                                            item: item,
                                            record: model.records[item.id],
                                            rawProposedAction: inspectedRawProposedAction,
                                            notionURL: notionURL
                                        ),
                                        notionURL: notionURL,
                                        chatCount: sharedEntries.count,
                                        onOpenDetails: {
                                            withAnimation(V2Theme.snappy) { selectedTab = .details }
                                        },
                                        onOpenChat: {
                                            withAnimation(V2Theme.snappy) { selectedTab = .conversation }
                                        }
                                    )
                                }
                            )

                        case .work:
                            if hasWorkProposal {
                                V2WorkProposalCard(
                                    summary: proposalSummary,
                                    agentName: originAgent.name,
                                    compact: false,
                                    onCopied: { showToast($0) }
                                )
                            }
                            if !cardDeliverables.isEmpty {
                                V2DeliverablesSection(
                                    deliverables: cardDeliverables,
                                    compact: false,
                                    showHeader: hasWorkProposal
                                )
                            } else if !hasWorkProposal {
                                Text("No completed work or previews on this card yet.")
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .padding(.vertical, 12)
                            }

                        case .conversation:
                            if !sharedEntries.isEmpty || sharedSending || awaitingAgentReplyUntil != nil {
                                conversationSection(for: item, entries: sharedEntries, notionPageID: notionPageID, originAgent: originAgent)
                                    .id("conversation-bottom")
                            } else {
                                Text("No conversation yet. Ask Gemini or give instructions to your agent below.")
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .padding(.vertical, 12)
                            }

                            if !messages.isEmpty || threadError != nil || loadingThread {
                                Rectangle().fill(V2Theme.border).frame(height: 1)
                                revisionThreadSection(notionPageID: notionPageID)
                            }

                        case .details:
                            detailMetadataTab(
                                item: item,
                                notesText: notesText,
                                kind: kind,
                                priority: priority,
                                originAgent: originAgent,
                                notionURL: notionURL,
                                twoColumn: cardWidth >= 740
                            )
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                }
                .background(V2Theme.surface)
                .clipped()
                .onChange(of: selectedTab) { _, _ in
                    scrollProxy.scrollTo("detail-tab-top", anchor: .top)
                }
                .onChange(of: unifiedConversationEntries(for: item).count) {
                    if selectedTab == .conversation {
                        withAnimation(V2Theme.snappy) {
                            scrollProxy.scrollTo("conversation-bottom", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: chatStore.isSending(pageID: notionPageID, taskID: item.id)) { _, isNowSending in
                    if isNowSending {
                        withAnimation(V2Theme.snappy) {
                            selectedTab = .conversation
                            scrollProxy.scrollTo("conversation-bottom", anchor: .bottom)
                        }
                    }
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Bottom Grok-style Gemini chat composer
            revisionComposer(
                for: item,
                notionPageID: notionPageID,
                notionURL: notionURL?.absoluteString,
                agent: originAgent
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(V2Theme.surface)
        }
        .background(V2Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous)
                .strokeBorder(V2Theme.borderStrong, lineWidth: 1)
        )
        .shadow(color: V2Theme.modalShadow, radius: 24, y: 10)
    }

    @ViewBuilder
    private func detailMetadataTab(
        item: TodoItem,
        notesText: String,
        kind: TaskKind,
        priority: TodoPriority?,
        originAgent: V2OriginAgent,
        notionURL: URL?,
        twoColumn: Bool = true
    ) -> some View {
        let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines)
        let person = model.person(for: item)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let due = V2TextHelpers.dueDisplay(item)
        let pickedUp = V2TextHelpers.firstPickedUpLabel(item: item, record: model.records[item.id])

        let leftPane = VStack(alignment: .leading, spacing: 14) {
            if !notesText.isEmpty {
                Text(notesText)
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 9) {
                detailFactRow("Status", value: V2Theme.statusShortLabel(item.status))
                detailFactRow("Client", value: (client?.isEmpty == false ? client! : "-"))
                detailFactRow("Person", value: (person?.isEmpty == false ? person! : "-"))
                detailFactRow("Agent", value: V2PlainText.friendlyAgentName(originAgent.name))
                detailFactRow("Type", value: kind.label)
                detailFactRow("Priority", value: priority?.rawValue.capitalized ?? "-")
                detailFactRow("Due", value: due?.label ?? "-", tint: due?.isOverdue == true ? V2Theme.overdueRed : V2Theme.textPrimary)
                detailFactRow("Source", value: item.displayOrigin.label)
                detailFactRow("Added", value: pickedUp ?? "-", tint: V2Theme.textSecondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
        }

        let rightPane = VStack(alignment: .leading, spacing: 10) {
            Text("SOURCE & LINKS")
                .font(V2Theme.sectionHeader)
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)

            if let sourceContext = V2SourceContext.resolve(
                item: item,
                record: model.records[item.id],
                rawProposedAction: inspectedRawProposedAction,
                notionURL: notionURL
            ) {
                V2SourceContextBar(context: sourceContext)
            }

            if item.url != nil || notionURL != nil {
                V2FlowLayout(spacing: 8, lineSpacing: 8) {
                    if let url = item.url, url != notionURL {
                        V2LinkPill(url: url, label: "Open original link")
                    }
                    if let notionURL {
                        V2LinkPill(url: notionURL, label: "Open in Notion")
                    }
                }
            } else {
                Text("No external links on this card.")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textTertiary)
            }
        }

        if twoColumn {
            HStack(alignment: .top, spacing: 18) {
                leftPane.frame(maxWidth: .infinity, alignment: .topLeading)
                rightPane.frame(width: 280, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                leftPane
                rightPane
            }
        }
    }

    private func detailFactRow(_ label: String, value: String, tint: Color = V2Theme.textPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func sourceAgentHelpText(_ agent: V2OriginAgent) -> String {
        "Your approvals and messages go to \(V2PlainText.friendlyAgentName(agent.name))."
    }

    // MARK: - Conversation Section

    private func agentMessageCount(in entries: [V2ConversationEntry]) -> Int {
        entries.reduce(0) { count, entry in
            switch entry.kind {
            case .agentMessage, .agentQuestion: return count + 1
            case .alexDecision, .systemRow: return count
            }
        }
    }

    private func localNowLabel() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'Local'"
        return formatter.string(from: Date())
    }

    private var chatStore: V2CardChatStore {
        V2CardChatStore.shared
    }

    private func unifiedConversationEntries(for item: TodoItem) -> [V2ConversationEntry] {
        let pageID = model.notionPageID(for: item)
        let base = chatStore.mergedConversation(pageID: pageID, taskID: item.id, fallbackLiveStatus: liveStatus)
        guard !optimisticConversationEntries.isEmpty else { return base }
        let seen = Set(base.map(V2CardChatStore.entryFingerprint))
        let extra = optimisticConversationEntries.filter { !seen.contains(V2CardChatStore.entryFingerprint($0)) }
        return base + extra
    }

    private func recordOptimisticConversation(for targetItem: TodoItem? = nil, label: String, text: String, agentName: String) {
        let entry = V2ConversationEntry(
            id: "opt-\(UUID().uuidString)",
            kind: .alexDecision(label: label, text: text),
            timestampLabel: localNowLabel(),
            isOptimistic: true
        )
        if let item = targetItem ?? currentItem {
            chatStore.appendOptimisticEntry(entry, pageID: model.notionPageID(for: item), taskID: item.id)
        }
        withAnimation(V2Theme.snappy) {
            optimisticConversationEntries.append(entry)
            awaitingBaselineAgentMessageCount = agentMessageCount(in: liveStatus.conversation)
            awaitingAgentName = agentName
            awaitingAgentReplyUntil = Date().addingTimeInterval(120)
        }
    }

    private func conversationEntryFingerprint(_ entry: V2ConversationEntry) -> String {
        V2CardChatStore.entryFingerprint(entry)
    }

    @ViewBuilder
    private func conversationSection(
        for item: TodoItem,
        entries allEntries: [V2ConversationEntry],
        notionPageID: String?,
        originAgent: V2OriginAgent
    ) -> some View {
        let isSendingShared = chatStore.isSending(pageID: notionPageID, taskID: item.id)
        let sendingSharedLabel = chatStore.sendingStatus(pageID: notionPageID, taskID: item.id)
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(allEntries) { entry in
                conversationRow(entry, defaultAgentName: originAgent.name)
            }

            if isSendingShared {
                HStack(alignment: .center, spacing: 9) {
                    V2ChatSpeakerAvatarView(speakerName: "Gemini", size: 24)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(V2Theme.focusBlue)
                        Text(sendingSharedLabel)
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
            } else if let until = awaitingAgentReplyUntil, Date() < until {
                let rawAgent = awaitingAgentName ?? originAgent.name
                let isGemini = rawAgent.lowercased().contains("gemini")
                let replyingAgent = isGemini ? "Gemini" : V2PlainText.friendlyAgentName(rawAgent)
                HStack(alignment: .center, spacing: 9) {
                    V2ChatSpeakerAvatarView(speakerName: replyingAgent, modelHint: rawAgent, size: 24)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(isGemini ? V2Theme.focusBlue : V2Theme.textSecondary)
                        Text(isGemini ? "Gemini is replying…" : "\(replyingAgent) is replying…")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }
        }
    }

    @ViewBuilder
    private func structuredAgentMessageBubble(_ rawProse: String, agentName: String) -> some View {
        V2StructuredChatBody(rawProse: rawProse, agentName: agentName, compact: false)
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private func conversationRow(_ entry: V2ConversationEntry, defaultAgentName: String) -> some View {
        switch entry.kind {
        case let .alexDecision(label, text):
            let badgeColor = decisionBadgeColor(label)
            let displayLabel = V2PlainText.friendlyDecisionBadge(label)
            let displayText = V2PlainText.humanize(text, agentName: defaultAgentName)
            HStack {
                Spacer(minLength: 90)
                VStack(alignment: .trailing, spacing: 4) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(displayLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .overlay(Capsule().strokeBorder(badgeColor.opacity(0.36), lineWidth: 1))
                        if !displayText.isEmpty {
                            Text(displayText)
                                .font(V2Theme.bodyRegular)
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))

                    if let ts = entry.timestampLabel {
                        Text("\(BrainConfig.current.userName) · \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.trailing, 4)
                    }
                }
            }

        case let .agentMessage(agentName, text):
            let isGemini = agentName.lowercased().contains("gemini")
            let displayAgent = isGemini ? "Gemini" : V2PlainText.friendlyAgentName(agentName)
            let extracted = V2ChatContentParser.extractChatContent(from: text, entryID: entry.id)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    V2ChatSpeakerAvatarView(speakerName: displayAgent, modelHint: agentName, size: 24)
                    Text(displayAgent)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if let ts = entry.timestampLabel {
                        Text("· \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(extracted.prose.isEmpty ? text : extracted.prose, forType: .string)
                        copiedChatEntryID = entry.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            if copiedChatEntryID == entry.id { copiedChatEntryID = nil }
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: copiedChatEntryID == entry.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10, weight: .semibold))
                            Text(copiedChatEntryID == entry.id ? "Copied" : "Copy")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(copiedChatEntryID == entry.id ? V2Theme.doneGreen : V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 10) {
                    if !extracted.prose.isEmpty {
                        structuredAgentMessageBubble(extracted.prose, agentName: displayAgent)
                    }

                    if let draft = extracted.interactiveDraft {
                        inlineChatDraftCard(entryID: entry.id, initialDraft: draft)
                    } else if let snippet = extracted.snippetDraft {
                        V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                            showToast(toast)
                        }
                    }
                }
                .padding(.leading, 32)
            }
            .padding(.trailing, 32)

        case let .systemRow(text):
            let cleanRow = V2PlainText.humanize(text, agentName: defaultAgentName)
            if !cleanRow.isEmpty {
                HStack(spacing: 8) {
                    Rectangle().fill(V2Theme.border).frame(height: 1).frame(maxWidth: 28)
                    Text(cleanRow)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .lineLimit(2)
                    if let ts = entry.timestampLabel {
                        Text("· \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary.opacity(0.8))
                    }
                    Rectangle().fill(V2Theme.border).frame(height: 1)
                }
                .padding(.vertical, 4)
            }

        case let .agentQuestion(question):
            let pageID = currentItem.flatMap { model.notionPageID(for: $0) }
            let taskID = currentItem?.id ?? ""
            let outbox = V2DecisionOutbox.shared
            let notionAnswer = liveStatus.answeredQuestions[question.id]?.answer
            let outboxAnswer = outbox.pendingOrDeliveredAnswer(pageID: pageID, taskID: taskID, questionID: question.id)
            let answered = notionAnswer ?? outboxAnswer ?? optimisticAnswers[question.id]
            let delivery = outbox.deliveryState(pageID: pageID, taskID: taskID, questionID: question.id) ?? (notionAnswer != nil ? .delivered : nil)
            let qAgent = V2PlainText.friendlyAgentName(question.agentName ?? defaultAgentName)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    V2ChatSpeakerAvatarView(speakerName: qAgent, modelHint: question.agentName, size: 24)
                    Text(qAgent)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if let ts = entry.timestampLabel {
                        Text("· \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(V2PlainText.markdownAttributed(question.question, agentName: qAgent))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(4)
                        .textSelection(.enabled)

                    if let answered {
                        let statusSuffix = (delivery == .sending || delivery == .retrying) ? " · Sending…" : " · Delivered"
                        Text("Answered: \(V2PlainText.humanize(answered))\(statusSuffix)")
                            .font(V2Theme.micro)
                            .foregroundStyle((delivery == .sending || delivery == .retrying) ? V2Theme.revisionOrange : V2Theme.doneGreen)
                    } else if !question.options.isEmpty {
                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(question.options) { option in
                                Button {
                                    pendingAgentQuestionConfirm = V2AgentQuestionConfirmPending(question: question, option: option)
                                } label: {
                                    Text(V2PlainText.humanize(option.label))
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(option.isDanger ? V2Theme.dangerRed : V2Theme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            V2Theme.surface,
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(
                                                option.isDanger ? V2Theme.dangerRed.opacity(0.30) : V2Theme.borderStrong,
                                                lineWidth: 1
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                .padding(.leading, 32)
            }
            .padding(.trailing, 32)
        }
    }

    // MARK: - Inline Interactive Draft Card Inside Conversation

    @ViewBuilder
    private func inlineChatDraftCard(entryID: String, initialDraft: V2InlineChatDraft) -> some View {
        let effective = inlineDraftOverrides[entryID] ?? initialDraft
        switch effective {
        case let .slack(slack):
            inlineChatSlackCard(entryID: entryID, slack: slack)
        case let .email(email):
            inlineChatEmailCard(entryID: entryID, email: email)
        }
    }

    private func inlineChatSlackCard(entryID: String, slack: V2EditableSlackDraft) -> some View {
        let bodyBinding = Binding<String>(
            get: {
                if case let .slack(cur) = inlineDraftOverrides[entryID] { return cur.body }
                return slack.body
            },
            set: { newValue in
                var copy = slack
                if case let .slack(cur) = inlineDraftOverrides[entryID] { copy = cur }
                copy.body = newValue
                inlineDraftOverrides[entryID] = .slack(copy)
            }
        )
        let latestSlack: V2EditableSlackDraft = {
            if case let .slack(cur) = inlineDraftOverrides[entryID] { return cur }
            return slack
        }()
        let resolvedWS = V2SlackAccounts.shared.resolveWorkspace(for: latestSlack)
        let usableWS: V2SlackWorkspaceRecord? = {
            guard let ws = resolvedWS.connected, V2SlackAccounts.shared.isUsable(ws) else { return nil }
            return ws
        }()
        let destLabel: String = {
            if let r = latestSlack.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                return V2DraftParser.parseDMTarget(from: r) ?? r
            }
            if let name = latestSlack.channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                if let dm = V2DraftParser.parseDMTarget(from: name) { return dm }
                return name.hasPrefix("#") ? name : "#\(name)"
            }
            let ch = latestSlack.channel.trimmingCharacters(in: .whitespacesAndNewlines)
            return V2DraftParser.parseDMTarget(from: ch) ?? (ch.isEmpty ? "Slack" : ch)
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                V2SourceIconView(.slack, size: 14)
                Text("Slack draft")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                if !latestSlack.displayHeader.isEmpty {
                    Text("· \(latestSlack.displayHeader)")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                }
                if !latestSlack.workspace.isEmpty {
                    V2Chip(
                        text: latestSlack.workspace,
                        color: V2Theme.textSecondary,
                        background: V2Theme.chipSurface,
                        border: V2Theme.border
                    )
                }
                Spacer()
                V2SecondaryButton(title: "Copy draft", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(latestSlack.clipboardText, forType: .string)
                    showToast("Slack draft copied")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 74,
                isEnabled: !sendingSlack,
                focusNonce: 0
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 8) {
                if let ws = usableWS {
                    V2PrimaryButton(
                        title: sendingSlack ? "Sending…" : "Send Slack message to \(destLabel)",
                        systemImage: "bubble.left.fill",
                        disabled: sendingSlack || latestSlack.clipboardText.isEmpty
                    ) {
                        slackSendError = nil
                        let primaryIsSlack: Bool = {
                            if let cur = currentItem, case .slack = V2DraftParser.parse(item: cur)?.kind { return true }
                            return false
                        }()
                        pendingSlackSend = V2SlackSendPending(
                            draft: latestSlack,
                            workspace: ws,
                            targetItem: currentItem,
                            isSideDraft: !primaryIsSlack,
                            inlineEntryID: entryID
                        )
                    }
                    .help("Review and send straight to \(ws.teamName) Slack")
                } else {
                    V2SecondaryButton(title: "Connect \(resolvedWS.displayName) Slack", systemImage: "bolt.horizontal.circle.fill", compact: true) {
                        NotificationCenter.default.post(name: .v2ShowConnectionsSlack, object: nil)
                    }
                }

                V2SecondaryButton(title: "Copy & open in Slack", systemImage: "doc.on.clipboard", compact: true) {
                    let person = currentItem.flatMap { model.records[$0.id]?.input.person }
                    V2SlackOpenHelper.copyAndOpen(draft: latestSlack, item: currentItem, person: person, onToast: showToast)
                }
                if let item = currentItem {
                    V2GhostButton(title: "Apply to draft", systemImage: "checkmark.circle", compact: true) {
                        let pageID = model.notionPageID(for: item)
                        let promoted = chatStore.promoteInlineDraft(
                            .slack(latestSlack),
                            for: item,
                            pageID: pageID,
                            model: model,
                            persistToNotion: true
                        )
                        draftAction = promoted
                        savedAction = promoted
                        showToast("💬 Applied to Action card")
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(V2Theme.surface)
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.cardShadow, radius: 6, y: 2)
    }

    private func inlineChatEmailCard(entryID: String, email: V2EditableEmailDraft) -> some View {
        let toBinding = Binding<String>(
            get: {
                if case let .email(cur) = inlineDraftOverrides[entryID] { return cur.toLine }
                return email.toLine
            },
            set: { newValue in
                var copy = email
                if case let .email(cur) = inlineDraftOverrides[entryID] { copy = cur }
                let parsed = V2DraftParser.parseRecipients(newValue)
                copy.to = parsed.isEmpty ? [newValue] : parsed
                inlineDraftOverrides[entryID] = .email(copy)
            }
        )
        let subjectBinding = Binding<String>(
            get: {
                if case let .email(cur) = inlineDraftOverrides[entryID] { return cur.subject }
                return email.subject
            },
            set: { newValue in
                var copy = email
                if case let .email(cur) = inlineDraftOverrides[entryID] { copy = cur }
                copy.subject = newValue
                inlineDraftOverrides[entryID] = .email(copy)
            }
        )
        let bodyBinding = Binding<String>(
            get: {
                if case let .email(cur) = inlineDraftOverrides[entryID] { return cur.body }
                return email.body
            },
            set: { newValue in
                var copy = email
                if case let .email(cur) = inlineDraftOverrides[entryID] { copy = cur }
                copy.body = newValue
                inlineDraftOverrides[entryID] = .email(copy)
            }
        )
        let latestEmail: V2EditableEmailDraft = {
            if case let .email(cur) = inlineDraftOverrides[entryID] { return cur }
            return email
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                V2SourceIconView(.gmail, size: 14)
                Text("Email draft")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                V2SecondaryButton(title: "Copy draft", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(latestEmail.clipboardText, forType: .string)
                    showToast("Email draft copied")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("To")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 44, alignment: .leading)
                    TextField("recipient@example.com", text: toBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                }
                HStack(spacing: 8) {
                    Text("Subject")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 44, alignment: .leading)
                    TextField("Subject", text: subjectBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 84,
                isEnabled: !directSend.sending,
                focusNonce: 0
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 8) {
                if let item = currentItem, (gmailAccount != nil || outlookAccount != nil) {
                    let canSend = !latestEmail.validToAddresses.isEmpty
                        && !latestEmail.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !latestEmail.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    V2PrimaryButton(
                        title: directSend.preparing ? "Preparing…" : "Send email",
                        systemImage: "paperplane.fill",
                        disabled: !canSend || directSend.preparing || directSend.sending
                    ) {
                        directSend.prepare(item: item, draft: latestEmail, gmailAccount: gmailAccount, model: model)
                    }
                } else {
                    V2SecondaryButton(title: "Connect email", systemImage: "envelope.badge", compact: true) {
                        directSend.showGmailSettings = true
                    }
                }
                if let item = currentItem {
                    V2GhostButton(title: "Apply to draft", systemImage: "checkmark.circle", compact: true) {
                        let pageID = model.notionPageID(for: item)
                        let promoted = chatStore.promoteInlineDraft(
                            .email(latestEmail),
                            for: item,
                            pageID: pageID,
                            model: model,
                            persistToNotion: true
                        )
                        draftAction = promoted
                        savedAction = promoted
                        directSend.retryGmail(for: item.id)
                        showToast("✉️ Applied to Action card")
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(V2Theme.surface)
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.cardShadow, radius: 6, y: 2)
    }

    // MARK: - Collapsible Activity Log (Notion History Summary)

    private func historySummaryLine() -> String {
        guard let latest = messages.last else { return "" }
        let raw = latest.role == .decision
            ? (latest.decisionBadge ?? latest.displayBodyText)
            : (latest.bodyText.isEmpty ? latest.heading : latest.bodyText)
        let compact = V2PlainText.humanize(raw)
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if compact.isEmpty { return "" }
        let clipped = compact.count > 72 ? String(compact.prefix(72)) + "…" : compact
        if let ts = latest.timestampLabel {
            return "Latest (\(ts)): \(clipped)"
        }
        return "Latest: \(clipped)"
    }

    @ViewBuilder
    private func revisionThreadSection(notionPageID: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(V2Theme.snappy) {
                        activityHistoryExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: activityHistoryExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                        Text("ACTIVITY LOG")
                            .font(V2Theme.sectionHeader)
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                        if !messages.isEmpty {
                            Text("(\(messages.count))")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        if loadingThread {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(V2Theme.textSecondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !activityHistoryExpanded {
                    let summary = historySummaryLine()
                    if !summary.isEmpty {
                        Text("· \(summary)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer()

                if let notionPageID, let item = currentItem {
                    V2GhostButton(title: "Refresh", systemImage: "arrow.clockwise", compact: true, disabled: loadingThread) {
                        Task { await loadPageInspection(item: item, pageID: notionPageID, showSpinner: true) }
                    }
                }
            }

            if let threadError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.revisionOrange)
                    Text(V2PlainText.humanize(threadError))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.25), lineWidth: 1))
            }

            if activityHistoryExpanded && !messages.isEmpty {
                VStack(spacing: 12) {
                    ForEach(messages) { message in
                        revisionBubble(message)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func revisionBubble(_ message: V2RevisionMessage) -> some View {
        switch message.role {
        case .request:
            HStack {
                Spacer(minLength: 90)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(V2PlainText.humanize(message.bodyText.isEmpty ? message.heading : message.bodyText))
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            V2Theme.surface,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(V2Theme.border, lineWidth: 1)
                        )

                    if let ts = message.timestampLabel {
                        Text("You · \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.trailing, 4)
                    }
                }
            }

        case .decision:
            let badgeText = message.decisionBadge ?? "Decision"
            let displayBadge = V2PlainText.friendlyDecisionBadge(badgeText)
            let badgeColor = decisionBadgeColor(badgeText)
            let body = V2PlainText.humanize(message.displayBodyText)

            HStack {
                Spacer(minLength: 90)
                VStack(alignment: .trailing, spacing: 5) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(displayBadge)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(Color.clear, in: Capsule())
                            .overlay(Capsule().strokeBorder(badgeColor.opacity(0.30), lineWidth: 1))

                        if !body.isEmpty {
                            Text(body)
                                .font(V2Theme.bodyRegular)
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        V2Theme.surface,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(badgeColor.opacity(0.28), lineWidth: 1)
                    )

                    if let ts = message.timestampLabel {
                        Text("You · \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.trailing, 4)
                    }
                }
            }

        case .agentReply:
            HStack(alignment: .top, spacing: 10) {
                V2ChatSpeakerAvatarView(
                    speakerName: currentItem.map { resolvedOriginAgent(for: $0).name } ?? "Chief of Staff",
                    size: 24
                )
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 5) {
                    V2StructuredChatBody(
                        rawProse: message.bodyText.isEmpty ? message.heading : message.bodyText,
                        agentName: currentItem.map { resolvedOriginAgent(for: $0).name } ?? "Agent",
                        compact: false
                    )
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        V2Theme.surface,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(V2Theme.border, lineWidth: 1)
                        )

                    if let ts = message.timestampLabel {
                        Text("Agent · \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.leading, 4)
                    }
                }
                Spacer(minLength: 90)
            }
        }
    }

    private func decisionBadgeColor(_ badge: String) -> Color {
        let lower = badge.lowercased()
        if lower.contains("already sent") || lower.contains("sent") || lower.contains("approved") || lower.contains("send") {
            return V2Theme.doneGreen
        }
        if lower.contains("discard") {
            return V2Theme.dangerRed
        }
        return V2Theme.revisionOrange
    }

    private func decisionBadgeIcon(_ badge: String) -> String {
        let lower = badge.lowercased()
        if lower.contains("already sent") || lower.contains("sent") {
            return "checkmark.circle.fill"
        }
        if lower.contains("approved") || lower.contains("send") {
            return "paperplane.fill"
        }
        if lower.contains("discard") {
            return "xmark.circle.fill"
        }
        return "arrow.uturn.left.circle.fill"
    }

    // MARK: - Bottom Revision Composer

    private func revisionComposer(
        for item: TodoItem,
        notionPageID: String?,
        notionURL: String?,
        agent: V2OriginAgent
    ) -> some View {
        let draftBinding = chatStore.draftBinding(pageID: notionPageID, taskID: item.id)
        let currentDraft = draftBinding.wrappedValue
        let isBusy = sendingRevision || chatStore.isSending(pageID: notionPageID, taskID: item.id)
        let hasText = !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Never block typing or queueing follow-up messages while Gemini is replying!
        let canSend = !sendingRevision && hasText

        return VStack(alignment: .leading, spacing: 6) {
            V2ChatContextTagsBar(
                taggedAgent: chatTaggedAgent,
                taggedTaskTitle: chatTaggedTask?.title,
                taggedClient: chatTaggedClient,
                onClearAgent: { withAnimation(V2Theme.snappy) { chatTaggedAgent = nil } },
                onClearTask: { withAnimation(V2Theme.snappy) { chatTaggedTask = nil } },
                onClearClient: { withAnimation(V2Theme.snappy) { chatTaggedClient = nil } }
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom, spacing: 8) {
                    ZStack(alignment: .topLeading) {
                        V2MultilineComposer(
                            text: draftBinding,
                            isFocused: $composerFocused,
                            focusNonce: composerFocusNonce,
                            isEnabled: !sendingRevision,
                            minHeight: 34,
                            maxHeight: 128,
                            measuredHeight: $composerHeight,
                            onSubmit: {
                                if !sendingRevision,
                                   !chatStore.draftText(pageID: notionPageID, taskID: item.id)
                                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    sendCardChatMessage(pageID: notionPageID, item: item, notionURL: notionURL, agent: agent)
                                }
                            }
                        )
                        .frame(height: composerHeight)

                        if currentDraft.isEmpty {
                            Text(
                                chatTaggedAgent != nil
                                    ? "Message @\(chatTaggedAgent!.displayName)…"
                                    : (isBusy ? "Send another message (queues right after Gemini)…" : "Message Gemini or ask for changes…")
                            )
                            .font(.system(size: 13.5))
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.leading, 9)
                            .padding(.top, 7)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .allowsHitTesting(false)
                        }
                    }

                    Button {
                        if canSend {
                            sendCardChatMessage(pageID: notionPageID, item: item, notionURL: notionURL, agent: agent)
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(canSend ? V2Theme.primaryFill : V2Theme.surface)
                                .overlay(Circle().strokeBorder(canSend ? Color.clear : V2Theme.border, lineWidth: 1))
                                .frame(width: 30, height: 30)
                            if isBusy && !hasText {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(V2Theme.textSecondary)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(canSend ? V2Theme.primaryForeground : V2Theme.textTertiary)
                            }
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .padding(.bottom, 2)
                    .help(isBusy ? "Queue follow-up message right after Gemini's current reply (Enter)" : "Chat with Gemini · delegates action requests to Chief of Staff (Enter · Shift+Enter for new line)")
                }

                HStack(spacing: 6) {
                    Button {
                        V2SharedAgentRoster.shared.loadIfNeeded()
                        showChatAgentPicker.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "at")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(chatTaggedAgent?.displayName ?? "Assign / tag agent")
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .foregroundStyle(chatTaggedAgent != nil ? V2Theme.focusBlue : V2Theme.textTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(chatTaggedAgent != nil ? V2Theme.focusBlue.opacity(0.42) : V2Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Tag an agent to route or reference in this chat")
                    .popover(isPresented: $showChatAgentPicker, arrowEdge: .top) {
                        V2AgentPickerPopover(
                            selectedAgent: chatTaggedAgent,
                            allowAutoOption: true
                        ) { chosen in
                            withAnimation(V2Theme.snappy) { chatTaggedAgent = chosen }
                            showChatAgentPicker = false
                        }
                    }

                    Button {
                        showChatContextPicker.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "tag")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Task / Client")
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .foregroundStyle((chatTaggedTask != nil || chatTaggedClient != nil) ? V2Theme.textPrimary : V2Theme.textTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder((chatTaggedTask != nil || chatTaggedClient != nil) ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Tag another task or client onto this conversation")
                    .popover(isPresented: $showChatContextPicker, arrowEdge: .top) {
                        V2ContextPickerPopover(
                            model: model,
                            selectedTaskID: chatTaggedTask?.id,
                            selectedClient: chatTaggedClient,
                            excludeTaskID: item.id,
                            onSelectTask: { taskRef in
                                withAnimation(V2Theme.snappy) { chatTaggedTask = taskRef }
                                showChatContextPicker = false
                            },
                            onSelectClient: { client in
                                withAnimation(V2Theme.snappy) { chatTaggedClient = client }
                                showChatContextPicker = false
                            }
                        )
                    }

                    Spacer()
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                V2Theme.surface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        composerFocused ? V2Theme.focusBlue.opacity(0.85) : V2Theme.borderStrong,
                        lineWidth: composerFocused ? 1.25 : 1
                    )
            )
        }
    }

    private func toastPill(_ text: String) -> some View {
        Text(V2PlainText.humanize(text))
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(V2Theme.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(V2Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
            .shadow(color: V2Theme.toastShadow, radius: 14, y: 6)
    }

    // MARK: - Navigation

    private func clearTextFocus() {
        composerFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func focusRevisionComposer(scrollProxy: ScrollViewProxy) {
        withAnimation(V2Theme.snappy) {
            scrollProxy.scrollTo("conversation-bottom", anchor: .bottom)
        }
        composerFocusNonce += 1
    }

    private func syncNavigatorCallbacks() {
        navigator.configure(
            canGoPrevious: { canGoPrevious },
            canGoNext: { canGoNext },
            onPrevious: { goPrevious() },
            onNext: { goNext() },
            onClose: { onClose() },
            onMarkDone: {
                if let item = currentItem, item.status != .done {
                    onMarkDone(item)
                }
            },
            isModalPresented: {
                directSend.confirmation != nil
                    || directSend.showGmailSettings
                    || stripeConfirmation != nil
                    || multiStepConfirmation != nil
                    || pendingAgentQuestionConfirm != nil
                    || pendingSlackSend != nil
                    || isExternalModalPresented
            }
        )
    }

    private func goPrevious() {
        guard !items.isEmpty else { return }
        let targetIndex: Int
        if let idx = currentIndex {
            guard idx > 0 else { return }
            targetIndex = idx - 1
        } else {
            guard lastKnownIndex > 0 else { return }
            targetIndex = min(lastKnownIndex - 1, items.count - 1)
        }
        navDirection = .previous
        lastKnownIndex = targetIndex
        withAnimation(V2Theme.spring) {
            currentItemID = items[targetIndex].id
        }
    }

    private func goNext() {
        guard !items.isEmpty else { return }
        let targetIndex: Int
        if let idx = currentIndex {
            guard idx + 1 < items.count else { return }
            targetIndex = idx + 1
        } else {
            guard lastKnownIndex < items.count else { return }
            targetIndex = lastKnownIndex
        }
        navDirection = .next
        lastKnownIndex = targetIndex
        withAnimation(V2Theme.spring) {
            currentItemID = items[targetIndex].id
        }
    }

    // MARK: - Notion Inspection, Save Edits & Decision Flows

    private func pollPageInspectionLoop(for item: TodoItem?) async {
        guard let item, let pageID = model.notionPageID(for: item) else {
            messages = []
            threadError = nil
            loadingThread = false
            return
        }
        await loadPageInspection(item: item, pageID: pageID, showSpinner: true, forceRefresh: false)
        while !Task.isCancelled {
            let now = Date()
            let fastPolling = (awaitingAgentReplyUntil.map { now < $0 } ?? false)
                || (fastPollUntil.map { now < $0 } ?? false)
            let intervalSeconds = fastPolling ? 5 : 20
            do {
                try await Task.sleep(for: .seconds(intervalSeconds))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await loadPageInspection(item: item, pageID: pageID, showSpinner: false, forceRefresh: true)
        }
    }

    private func loadPageInspection(item: TodoItem, pageID: String, showSpinner: Bool, forceRefresh: Bool = false) async {
        let targetID = item.id
        if showSpinner { loadingThread = true }
        defer {
            if showSpinner && currentItemID == targetID {
                loadingThread = false
            }
        }
        do {
            let inspection = try await V2RevisionService.shared.inspectPage(pageID: pageID, forceRefresh: forceRefresh)
            guard !Task.isCancelled, currentItemID == targetID else { return }
            chatStore.applyInspection(inspection, pageID: pageID, taskID: item.id)
            messages = inspection.messages
            bodySourceAgent = inspection.bodySourceAgent
            bodySession = inspection.bodySession
            bodyMentionsAlexBrain = inspection.mentionsAlexBrain
            inspectedRawProposedAction = inspection.proposedActionText
            liveStatus = inspection.liveStatus
            let serverFingerprints = Set(inspection.liveStatus.conversation.map(conversationEntryFingerprint))
            if !optimisticConversationEntries.isEmpty {
                optimisticConversationEntries.removeAll { serverFingerprints.contains(conversationEntryFingerprint($0)) }
            }
            if let until = awaitingAgentReplyUntil {
                let isGeminiPending = awaitingAgentName?.lowercased().contains("gemini") == true
                if !isGeminiPending {
                    let newCount = agentMessageCount(in: inspection.liveStatus.conversation)
                    if newCount > awaitingBaselineAgentMessageCount || Date() >= until {
                        awaitingAgentReplyUntil = nil
                        awaitingAgentName = nil
                        optimisticConversationEntries.removeAll { entry in
                            if case .systemRow = entry.kind { return false }
                            return true
                        }
                    }
                } else if Date() >= until {
                    awaitingAgentReplyUntil = nil
                    awaitingAgentName = nil
                }
            }
            if let fpUntil = fastPollUntil, Date() >= fpUntil {
                fastPollUntil = nil
            }
            threadError = nil
            model.revisionStore.syncFromThread(pageID: pageID, messages: inspection.messages)

            // Sync fresh Notion proposed action (or strictly newer chat ---DRAFT---) into editor
            // only when user has no unsaved edits. Never downgrade an already-parsed Slack or email
            // draft into `.plain` if Notion block inspection missed nested children or formatting.
            if !isDraftDirty {
                if var parsed = chatStore.resolvedAction(for: item, pageID: pageID, fallbackRaw: inspection.proposedActionText) {
                    let wouldDowngradeMessageDraft = (draftAction?.kind.isMessageDraft == true) && !parsed.kind.isMessageDraft
                    if !wouldDowngradeMessageDraft {
                        if case var .email(email) = parsed.kind,
                           !userEditedRecipients,
                           email.validToAddresses.isEmpty,
                           !directSend.autoFilledTo.isEmpty {
                            email.to = directSend.autoFilledTo
                            if email.cc.isEmpty && !directSend.autoFilledCc.isEmpty {
                                email.cc = directSend.autoFilledCc
                            }
                            if email.threadID == nil {
                                email.threadID = directSend.threadContext?.threadID
                            }
                            parsed.kind = .email(email)
                        }
                        draftAction = parsed
                        savedAction = parsed
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, currentItemID == targetID else { return }
            // Never flash a transient error banner during silent background polling when data is already visible.
            if showSpinner || (messages.isEmpty && liveStatus.conversation.isEmpty) {
                threadError = V2PlainText.friendlyError(error)
            }
        }
    }

    private func recordDraftEditLearningIfChanged(
        itemTitle: String,
        original: V2ParsedProposedAction?,
        edited: V2ParsedProposedAction?
    ) {
        guard let original, let edited else { return }
        switch (original.kind, edited.kind) {
        case let (.email(origMail), .email(newMail)):
            if origMail.body != newMail.body {
                V2GeminiChatService.triggerDraftEditLearning(
                    source: "Email draft edit (\(itemTitle))",
                    channel: "email",
                    originalText: origMail.body,
                    editedText: newMail.body
                )
            }
        case let (.slack(origSlack), .slack(newSlack)):
            if origSlack.cleanBody != newSlack.cleanBody {
                V2GeminiChatService.triggerDraftEditLearning(
                    source: "Slack draft edit (\(itemTitle))",
                    channel: "slack",
                    originalText: origSlack.cleanBody,
                    editedText: newSlack.cleanBody
                )
            }
        default:
            break
        }
    }

    private func saveDraftEdits(itemID: String, pageID: String) {
        guard let action = draftAction, !savingEdits else { return }
        let paragraphs = action.renderNotionParagraphs()
        guard !paragraphs.isEmpty else { return }
        let previousAction = savedAction
        let itemTitle = currentItem?.title ?? itemID
        savingEdits = true

        Task {
            do {
                try await V2RevisionService.shared.saveProposedActionEdits(
                    pageID: pageID,
                    newParagraphs: paragraphs
                )
                recordDraftEditLearningIfChanged(itemTitle: itemTitle, original: previousAction, edited: action)
                model.syncNow()
                guard currentItemID == itemID else { return }
                savingEdits = false
                savedAction = action
                chatStore.setPromotedAction(action, pageID: pageID, taskID: itemID)
                showToast("✅ Changes saved")
            } catch {
                guard currentItemID == itemID else { return }
                savingEdits = false
                showToast("Couldn’t save your changes. \(V2PlainText.friendlyError(error))")
            }
        }
    }

    private func loadGmailStateForCurrentItem() async {
        guard let item = currentItem, case let .email(emailDraft) = draftAction?.kind else { return }
        await directSend.loadGmail(
            item: item,
            record: model.records[item.id],
            currentDraft: emailDraft,
            isDirty: isDraftDirty,
            userEditedRecipients: { userEditedRecipients },
            gmailAccount: gmailAccount
        ) { prefilled in
            guard currentItemID == item.id,
                  !isDraftDirty,
                  !userEditedRecipients,
                  var current = draftAction,
                  case .email = current.kind else { return }
            current.kind = .email(prefilled)
            draftAction = current
            savedAction = current
        }
    }

    private func confirmDirectEmailSend(_ review: V2EmailConfirmation) {
        let item = review.item
        let pageID = model.notionPageID(for: item)
        let notionURL = model.notionPageURL(for: item)?.absoluteString
        let agent = resolvedOriginAgent(for: item)
        if case let .email(origMail) = savedAction?.kind, origMail.body != review.email.message.body {
            V2GeminiChatService.triggerDraftEditLearning(
                source: "Sent edited email (\(item.title))",
                channel: "email",
                originalText: origMail.body,
                editedText: review.email.message.body
            )
        }

        directSend.confirmSend(review, model: model) { delivered, _ in
            await recordDirectSendDecision(
                item: delivered.item,
                mail: delivered.email.message,
                pageID: pageID,
                notionURL: notionURL,
                agent: agent
            )
            let latest = model.items.first(where: { $0.id == delivered.item.id }) ?? delivered.item
            if latest.status != .done && latest.status != .archived {
                onMarkDone(latest)
                showToast("✉️ Sent · Moved to Done")
            }
        }
    }

    private func confirmAgentQuestionAnswer(_ pending: V2AgentQuestionConfirmPending) {
        guard let item = currentItem else { return }
        let pageID = model.notionPageID(for: item)
        let notionURL = model.notionPageURL(for: item)?.absoluteString
        let agent = resolvedOriginAgent(for: item)
        let qid = pending.question.id
        let answerLabel = pending.option.label

        // Move task to "Agents working" immediately while the agent acts on Your answer.
        if item.status != .inProgress {
            _ = model.move(id: item.id, to: .inProgress)
        }

        // Persist immediately into the app-level durable outbox (survives closing this window or quitting).
        _ = V2DecisionOutbox.shared.enqueueAnswer(
            pageID: pageID,
            taskID: item.id,
            title: item.title,
            notionURL: notionURL,
            agent: agent,
            questionID: qid,
            answer: answerLabel
        )
        optimisticAnswers[qid] = answerLabel
        recordOptimisticConversation(label: "Answered", text: answerLabel, agentName: agent.name)
        pendingAgentQuestionConfirm = nil
        submittingQuestionAnswer = false
        showToast("Sending your answer… \(V2PlainText.humanize(answerLabel))")
    }

    private func confirmDirectSlackSend(_ pending: V2SlackSendPending) {
        guard let item = pending.targetItem ?? currentItem, !sendingSlack else { return }
        let targetID = item.id
        let pageID = model.notionPageID(for: item)
        let notionURL = model.notionPageURL(for: item)?.absoluteString
        let agent = resolvedOriginAgent(for: item)
        if !pending.isSideDraft, case let .slack(origSlack) = savedAction?.kind, origSlack.cleanBody != pending.draft.cleanBody {
            V2GeminiChatService.triggerDraftEditLearning(
                source: "Sent edited Slack (\(item.title))",
                channel: "slack",
                originalText: origSlack.cleanBody,
                editedText: pending.draft.cleanBody
            )
        }
        sendingSlack = true
        slackSendError = nil

        Task {
            do {
                let receipt = try await V2SlackClient.shared.postDraft(
                    draft: pending.draft,
                    workspace: pending.workspace,
                    recipientEmail: nil
                )
                if currentItemID == targetID {
                    sendingSlack = false
                    pendingSlackSend = nil
                    slackReceipt = receipt
                }

                var summaryLines: [String] = []
                if let permalink = receipt.permalink, !permalink.isEmpty {
                    summaryLines.append("Permalink: \(permalink)")
                }
                summaryLines.append("Workspace: \(receipt.teamName)")
                summaryLines.append("Destination: \(receipt.destination)")
                let summaryText = summaryLines.joined(separator: "\n")

                if let pageID {
                    if let result = try? await V2RevisionService.shared.recordDecision(
                        pageID: pageID,
                        decision: .sent,
                        agent: agent,
                        title: item.title,
                        notionURL: notionURL,
                        finalText: summaryText,
                        customSentNotice: "Sent directly from TaskBoard to Slack. Do not send again."
                    ), currentItemID == targetID {
                        messages.append(result.message)
                    }
                }
                if pending.isSideDraft {
                    chatStore.appendOptimisticEntry(
                        V2ConversationEntry(
                            id: "side-slack-sent-\(UUID().uuidString)",
                            kind: .systemRow(text: "Sent Slack message to \(receipt.destination) in \(receipt.teamName)"),
                            timestampLabel: nil,
                            isOptimistic: true
                        ),
                        pageID: pageID,
                        taskID: targetID
                    )
                    showToast("💬 Sent to \(receipt.destination) in \(receipt.teamName)")
                } else {
                    let latest = model.items.first(where: { $0.id == targetID }) ?? item
                    if latest.status != .done && latest.status != .archived {
                        onMarkDone(latest)
                        showToast("💬 Sent to \(receipt.destination) · Moved to Done")
                    } else {
                        showToast("💬 Sent to \(receipt.destination) in \(receipt.teamName)")
                    }
                }
            } catch {
                if currentItemID == targetID {
                    sendingSlack = false
                    slackSendError = V2PlainText.friendlyError(error)
                }
            }
        }
    }

    /// Writes the Notion "Alex decision" section ("Already sent") and notifies the originating agent
    /// with `--decision sent` so it MUST NOT resend. Never calls `model.approveForSend`.
    private func recordDirectSendDecision(
        item: TodoItem,
        mail: GmailMessage,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent
    ) async {
        let targetID = item.id
        let finalText = V2DirectSendController.sentDecisionText(for: mail)
        let friendlyAgent = V2PlainText.friendlyAgentName(agent.name)

        if let pageID {
            do {
                let result = try await V2RevisionService.shared.recordDecision(
                    pageID: pageID,
                    decision: .sent,
                    agent: agent,
                    title: item.title,
                    notionURL: notionURL,
                    finalText: finalText
                )
                guard currentItemID == targetID else { return }
                bodySourceAgent = bodySourceAgent ?? agent.name
                savedAction = draftAction
                withAnimation(V2Theme.snappy) {
                    messages.append(result.message)
                    feedbackPill = result.routedOK
                        ? V2FeedbackPillState(text: "✅ Sent, \(friendlyAgent) knows", tone: .success)
                        : V2FeedbackPillState(text: "✅ Sent, but couldn’t notify \(friendlyAgent)", tone: .warning)
                }
                showToast(result.routedOK ? "✅ Sent, \(friendlyAgent) knows" : "✅ Sent, but couldn’t notify \(friendlyAgent)")
                await loadPageInspection(item: item, pageID: pageID, showSpinner: false)
            } catch {
                // Email was already delivered via Gmail; still route the already-sent notice so the agent does not resend.
                let routedOK = await V2RevisionService.shared.routeLocalOnlyDecision(
                    decision: .sent,
                    agent: agent,
                    taskID: item.id,
                    title: item.title,
                    text: finalText
                )
                guard currentItemID == targetID else { return }
                withAnimation(V2Theme.snappy) {
                    feedbackPill = routedOK
                        ? V2FeedbackPillState(text: "✅ Sent, \(friendlyAgent) knows (Notion didn’t update)", tone: .warning)
                        : V2FeedbackPillState(text: "✅ Sent, but couldn’t update Notion or notify \(friendlyAgent)", tone: .warning)
                }
                showToast(routedOK ? "✅ Sent, \(friendlyAgent) knows (Notion didn’t update)" : "✅ Sent, but couldn’t update Notion or notify \(friendlyAgent)")
            }
        } else {
            let routedOK = await V2RevisionService.shared.routeLocalOnlyDecision(
                decision: .sent,
                agent: agent,
                taskID: item.id,
                title: item.title,
                text: finalText
            )
            guard currentItemID == targetID else { return }
            withAnimation(V2Theme.snappy) {
                feedbackPill = routedOK
                    ? V2FeedbackPillState(text: "✅ Sent, \(friendlyAgent) knows", tone: .success)
                    : V2FeedbackPillState(text: "✅ Sent, but couldn’t notify \(friendlyAgent)", tone: .warning)
            }
            showToast(routedOK ? "✅ Sent, \(friendlyAgent) knows" : "✅ Sent, but couldn’t notify \(friendlyAgent)")
        }
    }

    private func handleRetryHandoff(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent
    ) {
        let lastText = liveStatus.lastApprovedDecisionText
            ?? draftAction?.kind.decisionText
            ?? item.proposedAction
            ?? item.title
        optimisticQueued = true
        handleHandBack(
            item: item,
            pageID: pageID,
            notionURL: notionURL,
            agent: agent,
            overrideFinalText: lastText
        )
    }

    private func handleAskForProposal(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent,
        reviseText: String
    ) {
        guard !submittingDecision, let pageID else { return }
        let targetID = item.id
        let friendlyAgent = V2PlainText.friendlyAgentName(agent.name)
        submittingDecision = true
        recordOptimisticConversation(for: item, label: "Revise", text: reviseText, agentName: agent.name)
        V2GeminiChatService.triggerConversationLearning(
            source: "Card revision (\(item.title))",
            userText: reviseText
        )
        Task {
            defer {
                if currentItemID == targetID { submittingDecision = false }
            }
            do {
                let result = try await V2RevisionService.shared.sendRevision(
                    pageID: pageID,
                    title: item.title,
                    notionURL: notionURL,
                    note: reviseText,
                    agent: agent
                )
                guard currentItemID == targetID else { return }
                withAnimation(V2Theme.snappy) {
                    messages.append(result.message)
                    feedbackPill = V2FeedbackPillState(
                        text: result.routedOK ? "Asked \(friendlyAgent) for a plan" : "Saved, but couldn’t reach \(friendlyAgent)",
                        tone: result.routedOK ? .success : .warning
                    )
                }
                showToast("Asked \(friendlyAgent) for next steps")
            } catch {
                guard currentItemID == targetID else { return }
                showToast("Couldn’t send that request. \(V2PlainText.friendlyError(error))")
            }
        }
    }

    private func handleHandBack(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent,
        overrideFinalText: String? = nil
    ) {
        guard !submittingDecision else { return }
        let targetID = item.id
        let friendlyAgent = V2PlainText.friendlyAgentName(agent.name)
        submittingDecision = true

        let actionSnapshot = draftAction
        let wasDirty = isDraftDirty
        let finalText = overrideFinalText ?? (actionSnapshot?.kind.decisionText ?? item.proposedAction ?? item.title)
        let editedBodyForApproval: String? = overrideFinalText ?? (wasDirty ? actionSnapshot?.kind.approvalEditedBody : nil)
        recordOptimisticConversation(for: item, label: "Approved", text: String(finalText.prefix(240)), agentName: agent.name)

        Task {
            do {
                if let pageID {
                    // Save dirty edits back to Notion (preserving Original draft toggle) before approving.
                    if wasDirty, let actionSnapshot {
                        let paragraphs = actionSnapshot.renderNotionParagraphs()
                        if !paragraphs.isEmpty {
                            try await V2RevisionService.shared.saveProposedActionEdits(
                                pageID: pageID,
                                newParagraphs: paragraphs
                            )
                            if currentItemID == targetID {
                                savedAction = actionSnapshot
                            }
                        }
                    }

                    // Deliver directly to Brain host primary brain via V2DecisionOutbox (fixes MacBook split-brain)
                    // while also mirroring the decision blocks to Notion.
                    _ = V2DecisionOutbox.shared.enqueueDecision(
                        pageID: pageID,
                        taskID: item.id,
                        title: item.title,
                        notionURL: notionURL,
                        decision: .send,
                        agent: agent,
                        finalText: finalText,
                        mirrorToNotion: true
                    )
                    model.liveSessions.clearReview(pageID: pageID, reason: "handed_back")
                    model.liveSessions.triggerImmediatePoll()

                    _ = model.approveForSend(item, editedBody: editedBodyForApproval)
                    guard currentItemID == targetID else { return }
                    bodySourceAgent = bodySourceAgent ?? agent.name
                    submittingDecision = false

                    let optimisticMsg = V2RevisionMessage(
                        id: "outbox-\(UUID().uuidString)",
                        role: .decision,
                        heading: "Approved, sent to \(friendlyAgent)",
                        timestampLabel: V2ConnectionsHelper.localDateTime(Date()),
                        date: Date(),
                        paragraphs: ["Sent to \(friendlyAgent) on Brain host."],
                        decisionBadge: "Approved"
                    )
                    withAnimation(V2Theme.snappy) {
                        messages.append(optimisticMsg)
                        feedbackPill = V2FeedbackPillState(text: "🤖 Sent to \(friendlyAgent) on Brain host", tone: .success)
                    }
                    showToast("🤖 Sent to \(friendlyAgent) on Brain host")
                    await loadPageInspection(item: item, pageID: pageID, showSpinner: false)
                } else {
                    _ = model.approveForSend(item, editedBody: nil)
                    let routedOK = await V2RevisionService.shared.routeLocalOnlyDecision(
                        decision: .send,
                        agent: agent,
                        taskID: item.id,
                        title: item.title,
                        text: finalText
                    )
                    guard currentItemID == targetID else { return }
                    submittingDecision = false
                    withAnimation(V2Theme.snappy) {
                        feedbackPill = routedOK
                            ? V2FeedbackPillState(text: "🤖 Sent to \(friendlyAgent)", tone: .success)
                            : V2FeedbackPillState(text: "Updated, but couldn’t reach \(friendlyAgent)", tone: .warning)
                    }
                    showToast(routedOK ? "🤖 Sent to \(friendlyAgent)" : "Updated, but couldn’t reach \(friendlyAgent)")
                }
            } catch {
                guard currentItemID == targetID else { return }
                submittingDecision = false
                showToast("Couldn’t save your approval. \(V2PlainText.friendlyError(error))")
            }
        }
    }

    private func handleDiscard(
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent
    ) {
        guard !submittingDecision else { return }
        let targetID = item.id
        let friendlyAgent = V2PlainText.friendlyAgentName(agent.name)
        submittingDecision = true

        Task {
            do {
                if let pageID {
                    let result = try await V2RevisionService.shared.recordDecision(
                        pageID: pageID,
                        decision: .discard,
                        agent: agent,
                        title: item.title,
                        notionURL: notionURL,
                        finalText: "Discarded by \(BrainConfig.current.userName)"
                    )
                    _ = model.archive(item)
                    guard currentItemID == targetID else { return }
                    bodySourceAgent = bodySourceAgent ?? agent.name
                    submittingDecision = false

                    withAnimation(V2Theme.snappy) {
                        messages.append(result.message)
                        feedbackPill = result.routedOK
                            ? V2FeedbackPillState(text: "Discarded, \(friendlyAgent) knows", tone: .destructive)
                            : V2FeedbackPillState(text: "Discarded, but couldn’t reach \(friendlyAgent)", tone: .warning)
                    }
                    showToast(result.routedOK ? "Discarded, \(friendlyAgent) knows" : "Discarded, but couldn’t reach \(friendlyAgent)")
                    await loadPageInspection(item: item, pageID: pageID, showSpinner: false)
                } else {
                    _ = model.archive(item)
                    let routedOK = await V2RevisionService.shared.routeLocalOnlyDecision(
                        decision: .discard,
                        agent: agent,
                        taskID: item.id,
                        title: item.title,
                        text: "Discarded by \(BrainConfig.current.userName)"
                    )
                    guard currentItemID == targetID else { return }
                    submittingDecision = false
                    withAnimation(V2Theme.snappy) {
                        feedbackPill = routedOK
                            ? V2FeedbackPillState(text: "Discarded, \(friendlyAgent) knows", tone: .destructive)
                            : V2FeedbackPillState(text: "Discarded, but couldn’t reach \(friendlyAgent)", tone: .warning)
                    }
                    showToast(routedOK ? "Discarded, \(friendlyAgent) knows" : "Discarded, but couldn’t reach \(friendlyAgent)")
                }
            } catch {
                guard currentItemID == targetID else { return }
                submittingDecision = false
                showToast("Couldn’t discard that task. \(V2PlainText.friendlyError(error))")
            }
        }
    }

    private func handleSendDecisionAnswer(
        answer: String,
        item: TodoItem,
        pageID: String?,
        notionURL: String?,
        agent: V2OriginAgent
    ) {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sendingRevision else { return }
        let targetID = item.id
        let friendlyAgent = V2PlainText.friendlyAgentName(agent.name)
        sendingRevision = true
        recordOptimisticConversation(for: item, label: "Answered", text: trimmed, agentName: agent.name)

        let formattedNote = "Answer to open question:\n\(trimmed)"
        Task {
            do {
                if let pageID {
                    let result = try await V2RevisionService.shared.sendRevision(
                        pageID: pageID,
                        title: item.title,
                        notionURL: notionURL,
                        note: formattedNote,
                        agent: agent
                    )
                    model.revisionStore.recordRequest(pageID: pageID, at: result.message.date ?? Date())
                    guard currentItemID == targetID else { return }
                    decisionAnswerText = ""
                    sendingRevision = false
                    threadError = nil
                    withAnimation(V2Theme.snappy) {
                        messages.append(result.message)
                        feedbackPill = result.routedOK
                            ? V2FeedbackPillState(text: "✅ Reply sent to \(friendlyAgent)", tone: .success)
                            : V2FeedbackPillState(text: "Saved, but couldn’t reach \(friendlyAgent)", tone: .warning)
                    }
                    showToast(result.routedOK ? "✅ Reply sent to \(friendlyAgent)" : "Saved, but couldn’t reach \(friendlyAgent)")
                    await loadPageInspection(item: item, pageID: pageID, showSpinner: false)
                } else {
                    let routedOK = await V2RevisionService.shared.routeLocalOnlyDecision(
                        decision: .revise,
                        agent: agent,
                        taskID: item.id,
                        title: item.title,
                        text: formattedNote
                    )
                    guard currentItemID == targetID else { return }
                    decisionAnswerText = ""
                    sendingRevision = false
                    withAnimation(V2Theme.snappy) {
                        feedbackPill = routedOK
                            ? V2FeedbackPillState(text: "✅ Reply sent to \(friendlyAgent)", tone: .success)
                            : V2FeedbackPillState(text: "Couldn’t reach \(friendlyAgent)", tone: .warning)
                    }
                    showToast(routedOK ? "✅ Reply sent to \(friendlyAgent)" : "Couldn’t reach \(friendlyAgent)")
                }
            } catch {
                guard currentItemID == targetID else { return }
                sendingRevision = false
                threadError = V2PlainText.friendlyError(error)
                showToast("Couldn’t send your reply")
            }
        }
    }

    private func buildCardChatSnapshot(for item: TodoItem) -> V2TaskChatSnapshot {
        let record = model.records[item.id]
        let dueStr: String? = item.due.map {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: $0)
        }
        let threadSummary = messages.suffix(6).map { msg -> String in
            let who = msg.role == .agentReply ? "Agent" : BrainConfig.current.userName
            return "[\(who)] \(msg.bodyText)"
        }.joined(separator: "\n\n")

        return V2TaskChatSnapshot(
            title: item.title,
            status: item.status.rawValue,
            origin: item.displayOrigin.rawValue,
            kind: item.kind.rawValue,
            client: item.client,
            person: model.person(for: item),
            due: dueStr,
            sourceURL: item.urlString,
            notes: item.notes,
            proposedAction: inspectedRawProposedAction ?? record?.input.proposedAction ?? item.proposedAction,
            notionThreadSummary: threadSummary.isEmpty ? nil : threadSummary
        )
    }

    private func recentCardConversationLines() -> [String] {
        let all = liveStatus.conversation + optimisticConversationEntries
        return all.suffix(12).compactMap { entry -> String? in
            switch entry.kind {
            case let .alexDecision(_, text):
                return text.isEmpty ? nil : "\(BrainConfig.current.userName): \(text)"
            case let .agentMessage(agentName, text):
                return text.isEmpty ? nil : "\(agentName): \(text)"
            case let .agentQuestion(q):
                return "Agent question: \(q.question)"
            case .systemRow:
                return nil
            }
        }
    }

    private func sendCardChatMessage(pageID: String?, item: TodoItem, notionURL: String?, agent: V2OriginAgent) {
        let rawDraft = chatStore.draftText(pageID: pageID, taskID: item.id)
        let trimmed = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sendingRevision else { return }

        var prefixes: [String] = []
        if let taggedAgent = chatTaggedAgent {
            prefixes.append("@\(taggedAgent.displayName)")
        }
        if let taggedTask = chatTaggedTask {
            prefixes.append("[Task: \(taggedTask.title)]")
        }
        if let taggedClient = chatTaggedClient, !taggedClient.isEmpty {
            prefixes.append("[Client: \(taggedClient)]")
        }
        let note = prefixes.isEmpty ? trimmed : "\(prefixes.joined(separator: " "))\n\(trimmed)"

        let snapshot = buildCardChatSnapshot(for: item)
        let targetItemID = item.id
        chatStore.setDraftText("", pageID: pageID, taskID: item.id)
        chatTaggedAgent = nil
        chatTaggedTask = nil
        chatTaggedClient = nil
        threadError = nil
        withAnimation(V2Theme.snappy) {
            selectedTab = .conversation
        }

        chatStore.sendCardChat(
            item: item,
            pageID: pageID,
            notionURL: notionURL,
            agent: agent,
            model: model,
            snapshot: snapshot,
            userMessage: note
        ) { delegated, hasInlineDraft, toast in
            guard currentItemID == targetItemID else { return }
            withAnimation(V2Theme.snappy) {
                if delegated {
                    fastPollUntil = Date().addingTimeInterval(180)
                    feedbackPill = V2FeedbackPillState(text: "Agents working · Chief of Staff is executing this", tone: .success)
                } else if hasInlineDraft {
                    feedbackPill = V2FeedbackPillState(text: "Draft ready to review & send below", tone: .success)
                } else {
                    feedbackPill = V2FeedbackPillState(text: "Gemini replied", tone: .success)
                }
            }
            showToast(toast)
        }
    }

    private func showToast(_ text: String) {
        withAnimation(V2Theme.snappy) {
            toastMessage = text
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            withAnimation(V2Theme.snappy) {
                if toastMessage == text { toastMessage = nil }
            }
        }
    }
}

// MARK: - Grok-Style Multiline Composer (NSTextView-backed: Enter to send, Shift+Enter for new line)

final class V2ComposerScrollView: NSScrollView {
    var minContentHeight: CGFloat = 34
    var maxContentHeight: CGFloat = 128
    var onMeasuredHeightChange: ((CGFloat) -> Void)?
    private var lastReportedHeight: CGFloat = 34

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: lastReportedHeight)
    }

    func computeRequiredHeight(forWidth availableWidth: CGFloat? = nil) -> CGFloat {
        guard let tv = documentView as? V2ComposerNSTextView,
              let lm = tv.layoutManager,
              let tc = tv.textContainer else {
            return minContentHeight
        }
        let width = availableWidth ?? contentSize.width
        let containerWidth = max(60, width - tv.textContainerInset.width * 2)
        if abs(tc.containerSize.width - containerWidth) > 0.5 {
            tc.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
        }
        lm.ensureLayout(for: tc)
        var usedHeight = lm.usedRect(for: tc).height
        let extra = lm.extraLineFragmentRect
        if extra.height > 0 {
            usedHeight = max(usedHeight, extra.maxY)
        }
        let singleLineFallback = ceil((tv.font?.ascender ?? 12) - (tv.font?.descender ?? -3) + (tv.font?.leading ?? 2))
        let rawTotal = max(singleLineFallback, usedHeight) + (tv.textContainerInset.height * 2) + 4
        return max(minContentHeight, min(maxContentHeight, ceil(rawTotal)))
    }

    func refreshTextLayoutAndHeight(scrollCursorIntoView: Bool = false) {
        guard let tv = documentView as? V2ComposerNSTextView else { return }
        let width = contentSize.width
        guard width > 20 else { return }

        let required = computeRequiredHeight(forWidth: width)
        let fullTextHeight: CGFloat = {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return required }
            lm.ensureLayout(for: tc)
            let used = max(lm.usedRect(for: tc).height, lm.extraLineFragmentRect.maxY)
            return ceil(used + tv.textContainerInset.height * 2 + 4)
        }()

        tv.minSize = NSSize(width: width, height: 0)
        tv.maxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let targetDocHeight = max(contentSize.height, fullTextHeight)
        if abs(tv.frame.width - width) > 0.5 || abs(tv.frame.height - targetDocHeight) > 0.5 {
            tv.frame = NSRect(x: 0, y: 0, width: width, height: targetDocHeight)
        }

        if abs(required - lastReportedHeight) > 0.5 {
            lastReportedHeight = required
            invalidateIntrinsicContentSize()
            onMeasuredHeightChange?(required)
        }

        if scrollCursorIntoView {
            tv.scrollRangeToVisible(tv.selectedRange())
        } else if tv.string.isEmpty {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
    }

    override func layout() {
        super.layout()
        refreshTextLayoutAndHeight(scrollCursorIntoView: false)
    }

    override func mouseDown(with event: NSEvent) {
        if let tv = documentView as? V2ComposerNSTextView, tv.isEditable {
            tv.allowProgrammaticFocus = true
            tv.suppressAutoFocusUntil = .distantPast
            if window?.firstResponder !== tv {
                window?.makeFirstResponder(tv)
            }
        }
        super.mouseDown(with: event)
    }
}

final class V2ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var allowProgrammaticFocus = false
    var allowAutoFocus = false
    /// Prevents unwanted AppKit auto-focus only during the brief initial mount window (350ms),
    /// without ever blocking user clicks, dictation (Wispr Flow), paste, or accessibility focus.
    var suppressAutoFocusUntil: Date = Date().addingTimeInterval(0.35)

    override func mouseDown(with event: NSEvent) {
        if isEditable {
            allowProgrammaticFocus = true
            suppressAutoFocusUntil = .distantPast
            if window?.firstResponder !== self {
                window?.makeFirstResponder(self)
            }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Escape while focused in the composer resigns focus smoothly instead of closing any parent overlay.
        if event.keyCode == 53 && !hasMarkedText() {
            window?.makeFirstResponder(nil)
            return
        }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn && !hasMarkedText() {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) || flags.contains(.option) {
                insertNewline(nil)
                return
            }
            if flags.isEmpty || flags.contains(.command) {
                onSubmit?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        // Only suppress automatic first-responder assignment during the brief initial overlay mount window.
        // Once mounted (or on any click, Tab, or programmatic focus), ALWAYS allow focusing seamlessly.
        let inInitialSuppressWindow = !allowAutoFocus && !allowProgrammaticFocus && Date() < suppressAutoFocusUntil
        if inInitialSuppressWindow && !isUserInitiatedFocus() {
            return false
        }
        allowProgrammaticFocus = false
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    private func isUserInitiatedFocus() -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let hitTarget: NSView = enclosingScrollView ?? self
            let point = hitTarget.convert(event.locationInWindow, from: nil)
            return hitTarget.bounds.insetBy(dx: -24, dy: -20).contains(point)
        case .keyDown:
            return event.keyCode == 48 // Tab
        default:
            return false
        }
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textColor = V2Theme.textPrimaryNSColor
        insertionPointColor = V2Theme.insertionPointNSColor
        needsDisplay = true
    }
}

struct V2MultilineComposer: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var focusNonce: Int = 0
    let isEnabled: Bool
    var allowAutoFocus: Bool = false
    var minHeight: CGFloat = 34
    var maxHeight: CGFloat = 128
    var measuredHeight: Binding<CGFloat>? = nil
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> V2ComposerScrollView {
        let scrollView = V2ComposerScrollView()
        scrollView.minContentHeight = minHeight
        scrollView.maxContentHeight = maxHeight
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = V2ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: minHeight))
        textView.delegate = context.coordinator
        textView.allowAutoFocus = allowAutoFocus
        textView.suppressAutoFocusUntil = allowAutoFocus ? .distantPast : Date().addingTimeInterval(0.35)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        textView.textColor = V2Theme.textPrimaryNSColor
        textView.insertionPointColor = V2Theme.insertionPointNSColor
        textView.textContainerInset = NSSize(width: 4, height: 7)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text
        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.flushAndSubmit()
        }
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            DispatchQueue.main.async {
                coordinator?.parent.isFocused = focused
            }
        }

        scrollView.onMeasuredHeightChange = { [weak coordinator = context.coordinator] height in
            DispatchQueue.main.async {
                if let binding = coordinator?.parent.measuredHeight, abs(binding.wrappedValue - height) > 0.5 {
                    binding.wrappedValue = height
                }
            }
        }

        scrollView.documentView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.textView = textView
        context.coordinator.lastFocusNonce = focusNonce
        return scrollView
    }

    func updateNSView(_ scrollView: V2ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        scrollView.minContentHeight = minHeight
        scrollView.maxContentHeight = maxHeight
        guard let textView = context.coordinator.textView else { return }
        textView.isEditable = isEnabled
        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.flushAndSubmit()
        }
        // Never clobber live IME/accent/dictation composition or re-enter during delegate updates.
        if !context.coordinator.isUpdatingFromDelegate && !textView.hasMarkedText() && textView.string != text {
            let previousRanges = textView.selectedRanges
            textView.string = text
            if !text.isEmpty, let first = previousRanges.first?.rangeValue, first.location <= (text as NSString).length {
                let clampedLen = min(first.length, (text as NSString).length - first.location)
                textView.setSelectedRange(NSRange(location: first.location, length: clampedLen))
            }
            scrollView.refreshTextLayoutAndHeight(scrollCursorIntoView: !text.isEmpty)
        }
        if focusNonce != context.coordinator.lastFocusNonce {
            context.coordinator.lastFocusNonce = focusNonce
            if focusNonce > 0, isEnabled {
                DispatchQueue.main.async {
                    textView.allowProgrammaticFocus = true
                    textView.suppressAutoFocusUntil = .distantPast
                    textView.window?.makeFirstResponder(textView)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: V2ComposerScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 400
        let height = nsView.computeRequiredHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: V2MultilineComposer
        weak var scrollView: V2ComposerScrollView?
        weak var textView: V2ComposerNSTextView?
        var lastFocusNonce: Int = 0
        var isUpdatingFromDelegate = false

        init(_ parent: V2MultilineComposer) {
            self.parent = parent
        }

        func flushAndSubmit() {
            if let tv = textView {
                if tv.hasMarkedText() {
                    tv.unmarkText()
                }
                let liveString = tv.string
                if liveString != parent.text {
                    isUpdatingFromDelegate = true
                    parent.text = liveString
                    isUpdatingFromDelegate = false
                }
            }
            parent.onSubmit()
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            isUpdatingFromDelegate = true
            parent.text = tv.string
            isUpdatingFromDelegate = false
            scrollView?.refreshTextLayoutAndHeight(scrollCursorIntoView: true)
        }
    }
}

// MARK: - Right-Column Quick Preview / Work CTA Card (Action Tab)

struct V2ActionPreviewQuickCard: View {
    let itemID: String
    let latestDeliverables: [V2DeliverableItem]
    let proposalSummary: V2ProposalSummary
    let hasWorkProposal: Bool
    let onOpenWorkTab: () -> Void
    let onToast: (String) -> Void

    @State private var busyID: String? = nil
    @State private var openError: String? = nil

    private var featuredDeliverable: V2DeliverableItem? {
        latestDeliverables.first(where: \.isHTMLPreview)
            ?? latestDeliverables.first(where: \.isLocalApp)
            ?? latestDeliverables.first(where: \.isVideo)
            ?? latestDeliverables.first(where: \.isArchive)
            ?? latestDeliverables.first
    }

    var body: some View {
        Group {
            if let featured = featuredDeliverable {
                deliverableCard(featured)
            } else if hasWorkProposal {
                proposalOnlyCard
            }
        }
        .onChange(of: itemID) { _, _ in
            busyID = nil
            openError = nil
        }
    }

    @ViewBuilder
    private func deliverableCard(_ item: V2DeliverableItem) -> some View {
        let isBusy = busyID != nil
        let accent: Color = {
            if item.isLocalApp { return V2Theme.doneGreen }
            if item.isHTMLPreview { return V2Theme.statusColor(.agentReview) }
            return V2Theme.focusBlue
        }()
        let eyebrow: String = {
            if item.isHTMLPreview { return "HTML PREVIEW READY" }
            if item.isLocalApp { return (item.live ?? false) ? "LOCALHOST LIVE" : "LOCALHOST PREVIEW" }
            if item.isVideo { return "VIDEO READY" }
            if item.isArchive { return "FILE READY" }
            return "COMPLETED WORK"
        }()
        let icon: String = {
            if item.isHTMLPreview { return "safari.fill" }
            if item.isLocalApp { return "desktopcomputer" }
            if item.isVideo { return "film.fill" }
            if item.isArchive { return "doc.zipper" }
            return "doc.text.fill"
        }()
        let extraCount = max(0, latestDeliverables.count - 1)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text(eyebrow)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(accent)
                Spacer(minLength: 4)
                if let date = item.formattedDate {
                    Text(date)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                        .fixedSize()
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.displayLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if hasWorkProposal, !proposalSummary.headline.isEmpty {
                    Text(proposalSummary.headline)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineSpacing(1.5)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !item.friendlySubtitle.isEmpty {
                    Text(item.friendlySubtitle)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 7) {
                if item.isHTMLPreview {
                    V2PrimaryButton(
                        title: busyID == item.id ? "Opening…" : "Preview HTML",
                        systemImage: "safari.fill",
                        disabled: isBusy
                    ) {
                        openDeliverable(item, revealInFinder: false)
                    }
                    .help("Syncs the full HTML preview bundle and opens it in your browser")

                    V2SecondaryButton(
                        title: "Work",
                        systemImage: "doc.on.doc",
                        compact: true,
                        disabled: isBusy
                    ) {
                        onOpenWorkTab()
                    }
                    .help("Open the Work tab to see all files and versions")
                } else if item.isLocalApp {
                    V2PrimaryButton(
                        title: busyID == item.id ? "Opening…" : "Open localhost",
                        systemImage: "desktopcomputer",
                        disabled: isBusy
                    ) {
                        openLocalhost(item)
                    }
                    .help("Opens \(item.effectiveLocalhostURL ?? "localhost") in your browser")

                    V2SecondaryButton(
                        title: "Work",
                        systemImage: "doc.on.doc",
                        compact: true,
                        disabled: isBusy
                    ) {
                        onOpenWorkTab()
                    }
                } else if item.isVideo {
                    V2PrimaryButton(
                        title: busyID == item.id ? "Opening…" : "Play video",
                        systemImage: "play.fill",
                        disabled: isBusy
                    ) {
                        openDeliverable(item, revealInFinder: false)
                    }

                    V2SecondaryButton(
                        title: "Downloads",
                        systemImage: "arrow.down.circle",
                        compact: true,
                        disabled: isBusy
                    ) {
                        saveToDownloads(item)
                    }
                } else if item.isArchive {
                    V2PrimaryButton(
                        title: busyID == item.id ? "Saving…" : "Save to Downloads",
                        systemImage: "arrow.down.circle.fill",
                        disabled: isBusy
                    ) {
                        saveToDownloads(item)
                    }

                    V2SecondaryButton(
                        title: "Work",
                        systemImage: "doc.on.doc",
                        compact: true,
                        disabled: isBusy
                    ) {
                        onOpenWorkTab()
                    }
                } else {
                    V2PrimaryButton(
                        title: "Open in Work",
                        systemImage: "doc.text",
                        disabled: isBusy
                    ) {
                        onOpenWorkTab()
                    }

                    V2SecondaryButton(
                        title: busyID == item.id ? "Opening…" : "Open",
                        systemImage: "arrow.up.right.square",
                        compact: true,
                        disabled: isBusy
                    ) {
                        openDeliverable(item, revealInFinder: false)
                    }
                }

                Spacer(minLength: 0)
            }

            if extraCount > 0 {
                Button {
                    onOpenWorkTab()
                } label: {
                    HStack(spacing: 4) {
                        Text("+\(extraCount) more \(extraCount == 1 ? "file" : "files") in Work tab")
                            .font(.system(size: 11, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }

            if let openError {
                Text(openError)
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 1)
        )
    }

    private var proposalOnlyCard: some View {
        let accent = V2Theme.focusBlue
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
                Text(proposalSummary.isProactiveBadge ? "PROACTIVE PROPOSAL" : "AGENT RESEARCH READY")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(accent)
                Spacer(minLength: 0)
            }

            if !proposalSummary.headline.isEmpty {
                Text(proposalSummary.headline)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(2)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                onOpenWorkTab()
            } label: {
                HStack(spacing: 5) {
                    Text("Open full brief in Work")
                        .font(.system(size: 11.5, weight: .semibold))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.30), lineWidth: 1)
        )
    }

    private func openDeliverable(_ item: V2DeliverableItem, revealInFinder: Bool) {
        let targetItemID = itemID
        busyID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.openDeliverable(item, revealInFinder: revealInFinder)
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    onToast(item.isHTMLPreview ? "Opened HTML preview" : "Opened \(item.shortName)")
                }
            } catch {
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }

    private func openLocalhost(_ item: V2DeliverableItem) {
        let targetItemID = itemID
        busyID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.openLocalhostPreview(item)
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    onToast("Opened localhost preview")
                }
            } catch {
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }

    private func saveToDownloads(_ item: V2DeliverableItem) {
        let targetItemID = itemID
        busyID = item.id
        openError = nil
        Task {
            do {
                _ = try await V2LiveSessionsStore.shared.saveDeliverableToDownloads(item, openAfter: false, revealInFinder: true)
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    onToast("Saved \(item.shortName) to Downloads")
                }
            } catch {
                await MainActor.run {
                    guard itemID == targetItemID else { return }
                    busyID = nil
                    openError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Always-Present Right-Column Task Context & Links Card (Action Tab)

struct V2ActionTaskContextCard: View {
    let item: TodoItem
    let person: String?
    let kind: TaskKind
    let originAgent: V2OriginAgent
    let notesText: String
    let sourceContext: V2SourceContext?
    let notionURL: URL?
    let chatCount: Int
    let onOpenDetails: () -> Void
    let onOpenChat: () -> Void

    var body: some View {
        let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines)
        let due = V2TextHelpers.dueDisplay(item)
        let trimmedNotes = notesText.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("CONTEXT & SOURCE")
                    .font(V2Theme.sectionHeader)
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)
                Spacer(minLength: 4)
                Button("Details") {
                    onOpenDetails()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V2Theme.focusBlue)
            }

            VStack(alignment: .leading, spacing: 6) {
                compactRow("Status", value: V2Theme.statusShortLabel(item.status))
                if let client, !client.isEmpty {
                    compactRow("Client", value: client)
                }
                if let person, !person.isEmpty, person.caseInsensitiveCompare(client ?? "") != .orderedSame {
                    compactRow("Person", value: person)
                }
                compactRow("Agent", value: V2PlainText.friendlyAgentName(originAgent.name))
                if let due {
                    compactRow("Due", value: due.label, tint: due.isOverdue ? V2Theme.overdueRed : V2Theme.textPrimary)
                }
                compactRow("Source", value: "\(item.displayOrigin.label) · \(kind.label)")
            }

            if !trimmedNotes.isEmpty {
                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)
                Text(trimmedNotes)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineSpacing(2.5)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let sourceContext {
                V2SourceContextBar(context: sourceContext)
            }

            if item.url != nil || notionURL != nil || chatCount > 0 {
                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    if let url = item.url, url != notionURL {
                        V2LinkPill(url: url, label: "Original link")
                    }
                    if let notionURL {
                        V2LinkPill(url: notionURL, label: "Notion")
                    }
                    if chatCount > 0 {
                        Button {
                            onOpenChat()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("\(chatCount) in Chat")
                                    .font(V2Theme.micro)
                            }
                            .foregroundStyle(V2Theme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(V2Theme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func compactRow(_ label: String, value: String, tint: Color = V2Theme.textPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 54, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
#endif
