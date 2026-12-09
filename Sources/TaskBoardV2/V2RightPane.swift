#if os(macOS)
import AppKit
import Shared
import SwiftUI

/// Collapsible right detail pane (~440 pt) shown when a card is selected on the board or list.
/// Supports direct 1-click actions (Send email + Open in Gmail, Send Slack + Copy & open in Slack,
/// Archive, Mark done) with full confirmation sheets and automatic move to Done on confirmed send.
struct V2RightPane: View {
    let item: TodoItem
    let model: V2Model
    let effectivePriority: TodoPriority?
    let onMarkDone: (TodoItem) -> Void
    var onArchive: ((TodoItem) -> Void)? = nil
    let onOpenFullDetail: () -> Void
    let onClose: () -> Void
    var embeddedInAgents: Bool = false

    @State private var copiedToast: String?
    @State private var directSend = V2DirectSendController()
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var gmailAccount: String?
    @AppStorage(OutlookSender.connectedKey, store: OutlookSender.preferences) private var outlookAccount: String?
    @State private var prefilledItemID: String?
    @State private var prefilledEmailDraft: V2EditableEmailDraft?
    @State private var baselineEmailDraft: V2EditableEmailDraft?
    @State private var userEditedRecipients = false
    @State private var savingEmailEdits = false
    @State private var prefilledSlackDraft: V2EditableSlackDraft?
    @State private var baselineSlackDraft: V2EditableSlackDraft?
    @State private var savingSlackEdits = false
    @State private var pendingSlackSend: V2SlackSendPending?
    @State private var sendingSlack = false
    @State private var slackSendError: String?
    @State private var inlineDraftOverrides: [String: V2InlineChatDraft] = [:]
    @State private var sentInlineEntryReceipts: [String: V2SlackSentReceipt] = [:]

    // Live Gemini chat & change orders (shared via V2CardChatStore.shared with V2DetailOverlay!)
    @State private var chatComposerText: String = ""
    @State private var chatComposerFocused: Bool = false
    @State private var chatFocusNonce: Int = 0
    @State private var chatComposerHeight: CGFloat = 34
    @State private var copiedChatEntryID: String? = nil
    @State private var chatTaggedAgent: V2AgentPickerOption? = nil
    @State private var chatTaggedTask: V2TaggedTaskRef? = nil
    @State private var chatTaggedClient: String? = nil
    @State private var showChatAgentPicker = false
    @State private var showChatContextPicker = false
    @State private var selectedTab: V2TaskPaneTab = .action

    private var chatPageID: String? {
        model.notionPageID(for: item)
    }

    private var chatStore: V2CardChatStore {
        V2CardChatStore.shared
    }

    private var sendingChat: Bool {
        chatStore.isSending(pageID: chatPageID, taskID: item.id)
    }

    private var loadingChatHistory: Bool {
        chatStore.isLoadingHistory(pageID: chatPageID, taskID: item.id)
    }

    private var sendingChatLabel: String {
        chatStore.sendingStatus(pageID: chatPageID, taskID: item.id)
    }

    private var isEmailDraftDirty: Bool {
        guard prefilledItemID == item.id, let current = prefilledEmailDraft, let baseline = baselineEmailDraft else { return false }
        return current != baseline
    }

    private var isSlackDraftDirty: Bool {
        guard prefilledItemID == item.id, let current = prefilledSlackDraft, let baseline = baselineSlackDraft else { return false }
        return current != baseline
    }

    var body: some View {
        let isRevision = model.isRevisionRequested(for: item)
        let kind = model.kind(for: item)
        let record = model.records[item.id]
        let notionURL = model.notionPageURL(for: item)
        let originAgent = V2OriginAgent.resolve(item: item, sessionLink: model.sessionLink(for: item))
        let parsedAction = chatStore.resolvedAction(for: item, pageID: chatPageID) ?? V2DraftParser.parse(item: item)
        let effectiveParsed = mergedParsedAction(parsedAction)
        let isEmailDraft: Bool = {
            if case .email = effectiveParsed?.kind { return true }
            return false
        }()
        let gmailLoadKey = V2GmailLoadKey(
            itemID: item.id,
            account: gmailAccount,
            outlookAccount: outlookAccount,
            attempt: directSend.loadAttempt,
            isEmailDraft: isEmailDraft
        )
        let classification = V2ActionClassifier.classify(
            item: item,
            record: record,
            parsed: effectiveParsed,
            agentName: originAgent.name,
            sentReceipt: directSend.effectiveReceipt(for: item)
        )

        VStack(spacing: 0) {
            // Top bar aligned to exact V2Theme.topBarHeight (64pt)
            HStack(spacing: 8) {
                V2StatusMenu(current: item.status) { nextStatus in
                    if nextStatus == .done {
                        onMarkDone(item)
                    } else {
                        _ = model.move(id: item.id, to: nextStatus)
                    }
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
                                        showToast("Follow-up reminder set for \(res.dateLabel)")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bell")
                                .font(.system(size: 11, weight: .medium))
                            Text("Remind")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(V2Theme.textSecondary)
                        .frame(height: 30)
                        .padding(.horizontal, 9)
                        .background(V2Theme.surface, in: remindShape)
                        .overlay(remindShape.strokeBorder(V2Theme.border, lineWidth: 1))
                        .contentShape(remindShape)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Move to Follow-ups with a future reminder date")
                }
                Spacer(minLength: 4)
                V2TopBarIconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    size: 30,
                    iconSize: 12.5,
                    helpText: "Open full view (Enter)"
                ) {
                    onOpenFullDetail()
                }
                if !embeddedInAgents {
                    V2TopBarIconButton(
                        systemImage: "xmark",
                        size: 30,
                        iconSize: 12.5,
                        helpText: "Close preview"
                    ) {
                        onClose()
                    }
                }
            }
            .padding(.top, embeddedInAgents ? 8 : 18)
            .padding(.bottom, 8)
            .padding(.horizontal, 16)
            .frame(height: embeddedInAgents ? 46 : V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            let notesText = item.notes.map(TaskDetailText.sanitize).map({ V2PlainText.humanize($0) }) ?? ""
            let chatEntries = combinedRightPaneChatEntries
            let cardDeliverables = model.deliverables(for: item)
            let partitionedDeliverables = V2DeliverablesSection.partitionLatestAndArchived(cardDeliverables)
            let latestDeliverables = partitionedDeliverables.latest
            let proposalSummary = V2ProposalSummaryExtractor.extract(
                item: item,
                parsed: effectiveParsed,
                classification: classification,
                reviewItem: model.reviewItem(for: item),
                deliverables: cardDeliverables
            )
            let hasWorkProposal = proposalSummary.isProactiveOrResearch && proposalSummary.hasWorkContent
            let workTabCount = latestDeliverables.count + (hasWorkProposal && latestDeliverables.isEmpty ? 1 : 0)
            let activeSession = model.liveSession(for: item)
            let showingReviewCard = activeSession == nil
                && model.reviewItem(for: item) != nil
                && model.effectiveStatus(for: item) == .agentReview
            let clientText = item.client?.trimmingCharacters(in: .whitespacesAndNewlines)
            let personText = model.person(for: item)?.trimmingCharacters(in: .whitespacesAndNewlines)

            // Pinned Midnight Header + 4-Tab Bar (fixed above scroll so Chat always starts cleanly at top)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    V2SourceIconView(SourceIcon(item: item), size: 13)
                    Text((clientText?.isEmpty == false ? clientText : nil) ?? item.displayOrigin.label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                    if let personText, !personText.isEmpty,
                       personText.caseInsensitiveCompare(clientText ?? "") != .orderedSame {
                        Text(personText)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 5) {
                        V2AgentAvatarView(agentName: originAgent.name, size: 16)
                        Text(V2PlainText.friendlyAgentName(originAgent.name))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Text(V2PlainText.humanize(item.title))
                    .font(.system(size: 17.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(V2Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                V2FlowLayout(spacing: 5, lineSpacing: 5) {
                    V2StyledChip(
                        text: kind.label,
                        tint: V2Theme.textSecondary,
                        style: .outline,
                        muted: true
                    )
                    if let priority = effectivePriority {
                        V2StyledChip(
                            text: "\(priority.rawValue.capitalized) priority",
                            tint: V2Theme.priorityColor(priority),
                            style: .outline
                        )
                    }
                    if effectiveParsed?.kind.isMessageDraft == true || V2ActionParseCache.shared.hasMessageDraft(for: item) {
                        V2StyledChip(
                            text: "Draft ready",
                            tint: V2Theme.focusBlue,
                            style: .outline
                        )
                    }
                    if isRevision {
                        V2StyledChip(
                            text: "Changes requested",
                            tint: V2Theme.revisionOrange,
                            style: .outline
                        )
                    }
                }

                V2UnderlineTabBar(
                    items: embeddedInAgents
                        ? [
                            .init(tab: .action, title: V2TaskPaneTab.action.label),
                            .init(tab: .work, title: V2TaskPaneTab.work.label, count: workTabCount == 0 ? nil : workTabCount),
                            .init(tab: .details, title: V2TaskPaneTab.details.label)
                        ]
                        : [
                            .init(tab: .action, title: V2TaskPaneTab.action.label),
                            .init(tab: .work, title: V2TaskPaneTab.work.label, count: workTabCount == 0 ? nil : workTabCount),
                            .init(tab: .conversation, title: V2TaskPaneTab.conversation.label, count: chatEntries.isEmpty ? nil : chatEntries.count),
                            .init(tab: .details, title: V2TaskPaneTab.details.label)
                        ],
                    selection: $selectedTab,
                    showBottomDivider: false
                )
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 0)
                            .id("right-pane-tab-top")

                        switch selectedTab {
                        case .action:
                            if let activeSession {
                                V2LiveAgentActivityPanel(session: activeSession, compact: true)
                            } else if let reviewItem = model.reviewItem(for: item), showingReviewCard {
                                V2AgentReviewSummaryCard(review: reviewItem, compact: true)
                            }

                            if activeSession == nil,
                               let signal = model.agentSignal(for: item),
                               !(showingReviewCard && signal.notificationKind == .movedToReview) {
                                V2AgentSignalBanner(
                                    signal: signal,
                                    compact: true,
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

                            if let highlight = model.reconcileHighlight(for: item) {
                                V2ReconcileHighlightBanner(highlight: highlight, compact: true) {
                                    withAnimation(V2Theme.snappy) {
                                        model.dismissReconcileHighlight(for: item)
                                    }
                                }
                            }

                            // Compact 1-row jump into Work tab when latest completed work, preview, or proactive proposal is ready
                            if let topLatest = latestDeliverables.first {
                                Button {
                                    withAnimation(V2Theme.snappy) {
                                        selectedTab = .work
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: topLatest.isLocalApp ? "desktopcomputer" : (topLatest.isHTMLPreview ? "safari" : (topLatest.isVideo ? "film" : (topLatest.isArchive ? "doc.zipper" : "doc.text"))))
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(V2Theme.statusColor(.agentReview))
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(latestDeliverables.count == 1 ? topLatest.displayLabel : "\(latestDeliverables.count) latest deliverables ready")
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineLimit(1)
                                            if hasWorkProposal, !proposalSummary.headline.isEmpty {
                                                Text(proposalSummary.headline)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(V2Theme.textSecondary)
                                                    .lineLimit(1)
                                            } else if let date = topLatest.formattedDate {
                                                Text("Latest · \(date)")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(V2Theme.textTertiary)
                                            }
                                        }
                                        Spacer(minLength: 6)
                                        Text("Open Work")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(V2Theme.surface, in: V2Theme.cardShape)
                                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                                    .contentShape(V2Theme.cardShape)
                                }
                                .buttonStyle(.plain)
                            } else if hasWorkProposal {
                                Button {
                                    withAnimation(V2Theme.snappy) {
                                        selectedTab = .work
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "lightbulb.fill")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(V2Theme.focusBlue)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(proposalSummary.isProactiveBadge ? "Proactive proposal & research" : "Proposal & research summary")
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineLimit(1)
                                            if !proposalSummary.headline.isEmpty {
                                                Text(proposalSummary.headline)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(V2Theme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 6)
                                        Text("Open Work")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(V2Theme.surface, in: V2Theme.cardShape)
                                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.focusBlue.opacity(0.28), lineWidth: 1))
                                    .contentShape(V2Theme.cardShape)
                                }
                                .buttonStyle(.plain)
                            }

                            V2ProposedActionView(
                                item: item,
                                parsedActionOverride: effectiveParsed,
                                compact: true,
                                emailDraftBinding: emailDraftBinding(from: effectiveParsed),
                                isEmailDirty: isEmailDraftDirty,
                                isSavingEmail: savingEmailEdits,
                                canSaveEmailToNotion: model.notionPageID(for: item) != nil,
                                onSaveEmail: {
                                    saveInlineEmailEdits(parsedAction: effectiveParsed)
                                },
                                onResetEmail: {
                                    if let baselineEmailDraft {
                                        prefilledEmailDraft = baselineEmailDraft
                                        userEditedRecipients = false
                                        showToast("Reverted unsaved email edits")
                                    }
                                },
                                onRecipientEdited: {
                                    userEditedRecipients = true
                                },
                                slackDraftBinding: slackDraftBinding(from: effectiveParsed),
                                isSlackDirty: isSlackDraftDirty,
                                isSavingSlack: savingSlackEdits,
                                canSaveSlackToNotion: model.notionPageID(for: item) != nil,
                                onSaveSlack: {
                                    saveInlineSlackEdits(parsedAction: effectiveParsed)
                                },
                                onResetSlack: {
                                    if let baselineSlackDraft {
                                        prefilledSlackDraft = baselineSlackDraft
                                        showToast("Reverted unsaved Slack edits")
                                    }
                                },
                                onSwitchChannel: { chosen in
                                    chatStore.clearPromotedAction(pageID: chatPageID, taskID: item.id)
                                    V2ChannelChoiceStore.setChoice(chosen, for: item.id)
                                    prefilledItemID = nil
                                    prefilledEmailDraft = nil
                                    baselineEmailDraft = nil
                                    prefilledSlackDraft = nil
                                    baselineSlackDraft = nil
                                    userEditedRecipients = false
                                    Task { await loadDirectSendContext() }
                                    showToast(chosen == .email ? "Switched draft to Email (Gmail)" : "Switched draft to Slack")
                                }
                            ) { message in
                                showToast(message)
                            }
                            .id(item.id)

                            if effectiveParsed == nil && latestDeliverables.isEmpty && activeSession == nil && !showingReviewCard {
                                Text(notesText.isEmpty ? "No draft or proposed steps yet. Ask Gemini below to prepare one." : notesText)
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(3.5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(V2Theme.surface, in: V2Theme.cardShape)
                                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                            }

                        case .work:
                            if hasWorkProposal {
                                V2WorkProposalCard(
                                    summary: proposalSummary,
                                    agentName: originAgent.name,
                                    compact: true,
                                    onCopied: { showToast($0) }
                                )
                                .id(item.id)
                            }
                            if !cardDeliverables.isEmpty {
                                V2DeliverablesSection(
                                    deliverables: cardDeliverables,
                                    compact: true,
                                    showHeader: hasWorkProposal
                                )
                                .id(item.id)
                            } else if !hasWorkProposal {
                                Text("No completed work or previews on this card yet.")
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .padding(.vertical, 10)
                            }

                        case .conversation:
                            rightPaneConversationSection(originAgent: originAgent)

                            Color.clear
                                .frame(height: 1)
                                .id("right-pane-chat-bottom")

                        case .details:
                            if !notesText.isEmpty {
                                Text(notesText)
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(13)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(V2Theme.surface, in: V2Theme.cardShape)
                                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                            }

                            metadataCard(notionURL: notionURL, record: record, originAgent: originAgent, kind: kind)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                }
                .background(V2Theme.surface)
                .clipped()
                .onChange(of: item.id) { _, _ in
                    selectedTab = .action
                    chatTaggedAgent = nil
                    chatTaggedTask = nil
                    chatTaggedClient = nil
                    showChatAgentPicker = false
                    showChatContextPicker = false
                    copiedChatEntryID = nil
                    chatComposerHeight = 32
                    pendingSlackSend = nil
                    slackSendError = nil
                    scrollProxy.scrollTo("right-pane-tab-top", anchor: .top)
                }
                .onChange(of: selectedTab) { _, _ in
                    scrollProxy.scrollTo("right-pane-tab-top", anchor: .top)
                }
                .onChange(of: combinedRightPaneChatEntries.count) { _, _ in
                    if selectedTab == .conversation {
                        withAnimation(V2Theme.snappy) {
                            scrollProxy.scrollTo("right-pane-chat-bottom", anchor: .bottom)
                        }
                    }
                }
                .onChange(of: sendingChat) { _, isSending in
                    if isSending && !embeddedInAgents {
                        withAnimation(V2Theme.snappy) {
                            selectedTab = .conversation
                            scrollProxy.scrollTo("right-pane-chat-bottom", anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    if embeddedInAgents && selectedTab == .conversation {
                        selectedTab = .action
                    }
                }
            }

            if !embeddedInAgents {
                Rectangle().fill(V2Theme.border).frame(height: 1)

                // Docked Gemini chat & change-order composer (always reachable in the right slide-over pane)
                rightPaneChatComposer(
                    notionPageID: model.notionPageID(for: item),
                    notionURL: notionURL?.absoluteString,
                    originAgent: originAgent
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(V2Theme.surface)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Docked action footer: Primary Recommended CTA (Send email / Open in Gmail / Send Slack / etc.) + secondary controls
            bottomActionFooter(
                parsedAction: effectiveParsed,
                classification: classification,
                originAgent: originAgent
            )
        }
        .frame(
            minWidth: embeddedInAgents ? 340 : 460,
            idealWidth: embeddedInAgents ? nil : 460,
            maxWidth: embeddedInAgents ? .infinity : 460
        )
        .background(V2Theme.surface)
        .overlay(alignment: .leading) {
            if !embeddedInAgents {
                Rectangle().fill(V2Theme.border).frame(width: 1)
            }
        }
        .overlay(alignment: .bottom) {
            if let copiedToast {
                Text(V2PlainText.humanize(copiedToast))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                    .padding(.bottom, 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: gmailLoadKey) {
            await loadDirectSendContext()
        }
        .task(id: item.id) {
            await loadRightPaneConversation()
        }
        .onChange(of: chatStore.resolvedDraftFingerprint(for: item, pageID: chatPageID)) { _, _ in
            Task { await loadDirectSendContext() }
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
                    confirmDirectEmailSend(review, originAgent: originAgent)
                }
            )
            .interactiveDismissDisabled(directSend.sending)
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
                    confirmDirectSlackSend(pending, originAgent: originAgent)
                }
            )
            .interactiveDismissDisabled(sendingSlack)
        }
        .sheet(isPresented: Binding(
            get: { directSend.showGmailSettings },
            set: { directSend.showGmailSettings = $0 }
        )) {
            V2GmailSettingsSheet {
                directSend.showGmailSettings = false
                directSend.retryGmail(for: item.id)
            }
        }
    }

    // MARK: - Docked Action Footer

    @ViewBuilder
    private func bottomActionFooter(
        parsedAction: V2ParsedProposedAction?,
        classification: V2ActionClassification,
        originAgent: V2OriginAgent
    ) -> some View {
        let busy = directSend.preparing || directSend.sending || sendingSlack
        let recommendedIsArchive: Bool = {
            if case .archive = classification.primaryCTA { return true }
            return false
        }()
        let recommendedIsMarkDone: Bool = {
            if case .markDone = classification.primaryCTA { return true }
            return false
        }()

        VStack(alignment: .leading, spacing: 10) {
            if item.status != .done && item.status != .archived {
                primaryActionRow(
                    parsedAction: parsedAction,
                    classification: classification,
                    originAgent: originAgent,
                    busy: busy
                )
            }

            if let prepareError = directSend.prepareError, directSend.confirmation == nil {
                Text(V2PlainText.humanize(prepareError))
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let slackSendError, pendingSlackSend == nil {
                Text(V2PlainText.humanize(slackSendError))
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Secondary utility row
            HStack(spacing: 8) {
                if item.status != .done {
                    if recommendedIsMarkDone {
                        // Already shown as primary above; keep Archive + Open & edit below
                        if item.status != .archived {
                            V2SecondaryButton(title: "Archive", systemImage: "archivebox", compact: true, disabled: busy) {
                                performArchive()
                            }
                        }
                    } else if recommendedIsArchive {
                        V2SecondaryButton(title: "Mark done", systemImage: "checkmark", compact: true, disabled: busy) {
                            onMarkDone(item)
                        }
                        .keyboardShortcut("d", modifiers: [.command])
                    } else {
                        V2SecondaryButton(title: "Mark done", systemImage: "checkmark", compact: true, disabled: busy) {
                            onMarkDone(item)
                        }
                        .keyboardShortcut("d", modifiers: [.command])
                        .help("Mark done and open the next task (⌘D)")

                        if item.status != .backlog && item.status != .archived {
                            V2SecondaryButton(title: "Backlog", systemImage: "tray.full", compact: true, disabled: busy) {
                                withAnimation(V2Theme.snappy) {
                                    _ = model.move(id: item.id, to: .backlog)
                                }
                                showToast("Moved to Backlog")
                            }
                            .help("Park this task in Backlog without archiving")
                        }

                        if item.status != .archived {
                            V2SecondaryButton(title: "Archive", systemImage: "archivebox", compact: true, disabled: busy) {
                                performArchive()
                            }
                            .help("Archive this task")
                        }
                    }
                } else {
                    V2StyledChip(text: "Done", tint: V2Theme.doneGreen, style: .outline)
                }

                Spacer()

                V2GhostButton(title: "Open & edit", systemImage: "bubble.left.and.bubble.right", compact: true) {
                    onOpenFullDetail()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(V2Theme.surface)
    }

    @ViewBuilder
    private func primaryActionRow(
        parsedAction: V2ParsedProposedAction?,
        classification: V2ActionClassification,
        originAgent: V2OriginAgent,
        busy: Bool
    ) -> some View {
        switch parsedAction?.kind {
        case let .email(email):
            if directSend.effectiveReceipt(for: item) == nil {
                let placeholders = V2DraftParser.detectPlaceholders(in: email.subject + "\n" + email.body)
                let canSend = placeholders.isEmpty && directSend.canDirectSend(
                    item: item,
                    draft: email,
                    gmailAccount: gmailAccount,
                    busy: busy
                )
                let sendTitle: String = {
                    if case let .sendEmail(title, _) = classification.primaryCTA {
                        return title
                    }
                    let name = V2ActionClassifier.recipientFirstName(from: email.to, fallbackPerson: model.person(for: item))
                    return name.isEmpty ? "Send email" : "Send email to \(name)"
                }()
                let gmailURL = V2GmailThreadLink.url(
                    threadID: directSend.threadContext?.threadID ?? email.threadID,
                    subject: email.subject,
                    recipient: email.validToAddresses.first
                )
                let disabledHint = placeholders.first.map { "Fill in \($0) above before sending" }
                    ?? directSend.disabledHint(item: item, draft: email, gmailAccount: gmailAccount)
                let buttonTitle: String = {
                    if directSend.preparing { return "Getting ready…" }
                    if directSend.loadingGmail { return "Checking Gmail…" }
                    if directSend.resolvingRecipients && email.validToAddresses.isEmpty { return "Finding email…" }
                    return sendTitle
                }()

                VStack(alignment: .leading, spacing: 8) {
                    if !placeholders.isEmpty {
                        rightPanePlaceholderBanner(placeholders)
                    }

                    V2FlowLayout(spacing: 8, lineSpacing: 8) {
                        V2PrimaryButton(
                            title: buttonTitle,
                            systemImage: "envelope.fill",
                            disabled: !canSend
                        ) {
                            directSend.prepare(
                                item: item,
                                draft: email,
                                gmailAccount: gmailAccount,
                                model: model
                            )
                        }
                        .help(disabledHint ?? "Review and send directly from Gmail (moves to Done after sending)")

                        if let gmailURL {
                            V2SecondaryButton(
                                title: "Open in Gmail",
                                systemImage: "arrow.up.right.square"
                            ) {
                                NSWorkspace.shared.open(gmailURL)
                            }
                            .help("Open this email conversation in Gmail")
                        }
                    }

                    if let senderError = directSend.senderError {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(V2PlainText.humanize(senderError))
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.dangerRed)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                V2GhostButton(title: "Try again", compact: true) {
                                    directSend.retryGmail(for: item.id)
                                }
                                V2GhostButton(title: "Gmail settings", compact: true) {
                                    directSend.showGmailSettings = true
                                }
                            }
                        }
                    } else if !canSend, placeholders.isEmpty, let disabledHint,
                              !directSend.loadingGmail,
                              !(directSend.resolvingRecipients && email.validToAddresses.isEmpty) {
                        HStack(spacing: 6) {
                            Text(V2PlainText.humanize(disabledHint))
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            if gmailAccount == nil && outlookAccount == nil {
                                V2GhostButton(title: "Connect", compact: true) {
                                    directSend.showGmailSettings = true
                                }
                            }
                        }
                    }
                }
            }

        case let .slack(slack):
            let resolvedWS = V2SlackAccounts.shared.resolveWorkspace(for: slack)
            let usableWS: V2SlackWorkspaceRecord? = {
                guard let ws = resolvedWS.connected, V2SlackAccounts.shared.isUsable(ws) else { return nil }
                return ws
            }()
            let placeholders = V2DraftParser.detectPlaceholders(in: slack.body)
            let sendTitle: String = {
                if case let .sendSlack(title, _) = classification.primaryCTA {
                    return title
                }
                let dest = slack.displayHeader.isEmpty ? slack.channel : slack.displayHeader
                return dest.isEmpty ? "Send Slack message" : "Send Slack message to \(dest)"
            }()

            VStack(alignment: .leading, spacing: 8) {
                if !placeholders.isEmpty {
                    rightPanePlaceholderBanner(placeholders)
                }

                V2FlowLayout(spacing: 8, lineSpacing: 8) {
                    if let ws = usableWS {
                        V2PrimaryButton(
                            title: sendingSlack ? "Sending…" : sendTitle,
                            systemImage: "bubble.left.fill",
                            disabled: busy || slack.clipboardText.isEmpty || !placeholders.isEmpty
                        ) {
                            slackSendError = nil
                            pendingSlackSend = V2SlackSendPending(draft: slack, workspace: ws, targetItem: item)
                        }
                        .help(placeholders.first.map { "Fill in \($0) before sending" } ?? "Review and send straight to \(ws.teamName) Slack (moves to Done after sending)")
                    } else {
                        V2SecondaryButton(
                            title: "Connect \(resolvedWS.displayName) Slack",
                            systemImage: "bolt.horizontal.circle.fill"
                        ) {
                            NotificationCenter.default.post(name: .v2ShowConnectionsSlack, object: nil)
                        }
                    }

                    V2SecondaryButton(
                        title: "Copy & open in Slack",
                        systemImage: "doc.on.clipboard"
                    ) {
                        let person = model.records[item.id]?.input.person
                        V2SlackOpenHelper.copyAndOpen(draft: slack, item: item, person: person, onToast: showToast)
                    }
                }
            }

        default:
            switch classification.primaryCTA {
            case let .archive(title, icon):
                V2PrimaryButton(title: title, systemImage: icon, disabled: busy) {
                    performArchive()
                }
                .help("Recommended action: archive this task")

            case let .markDone(title, icon):
                V2PrimaryButton(title: title, systemImage: icon, disabled: busy) {
                    onMarkDone(item)
                }
                .help("Recommended action: mark this task done")

            case let .approveStripe(title, icon, _):
                V2PrimaryButton(title: title, systemImage: icon) {
                    onOpenFullDetail()
                }
                .help("Open full view to review Stripe details before approving")

            case let .approveAllSteps(title, icon, _):
                V2PrimaryButton(title: title, systemImage: icon) {
                    onOpenFullDetail()
                }
                .help("Open full view to review and approve all steps")

            case let .approveAgentPlan(title, icon):
                V2PrimaryButton(title: title, systemImage: icon) {
                    onOpenFullDetail()
                }
                .help("Open full view to review and approve this plan")

            case let .answerDecision(title, icon, _):
                V2PrimaryButton(title: title, systemImage: icon) {
                    onOpenFullDetail()
                }
                .help("Open full view to answer this question")

            case let .askForProposal(title, icon, _):
                V2PrimaryButton(title: title, systemImage: icon) {
                    onOpenFullDetail()
                }

            default:
                EmptyView()
            }
        }
    }

    // MARK: - Direct Send Helpers

    private func rightPanePlaceholderBanner(_ placeholders: [String]) -> some View {
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: "list.bullet.rectangle.portrait")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(V2Theme.revisionOrange)
            Text("Fill in \(placeholders.count) \(placeholders.count == 1 ? "detail" : "details") in the table above to unlock Send")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
    }

    private func mergedParsedAction(_ parsed: V2ParsedProposedAction?) -> V2ParsedProposedAction? {
        guard var parsed else { return nil }
        guard prefilledItemID == item.id else { return parsed }
        if case .email = parsed.kind, let prefilled = prefilledEmailDraft {
            parsed.kind = .email(prefilled)
        } else if case .slack = parsed.kind, let prefilledSlack = prefilledSlackDraft {
            parsed.kind = .slack(prefilledSlack)
        }
        return parsed
    }

    private func slackDraftBinding(from parsed: V2ParsedProposedAction?) -> Binding<V2EditableSlackDraft>? {
        guard case let .slack(initial) = parsed?.kind else { return nil }
        return Binding<V2EditableSlackDraft>(
            get: { (prefilledItemID == item.id ? prefilledSlackDraft : nil) ?? initial },
            set: { updated in
                if prefilledItemID != item.id || baselineSlackDraft == nil {
                    baselineSlackDraft = (prefilledItemID == item.id ? prefilledSlackDraft : nil) ?? initial
                }
                prefilledItemID = item.id
                prefilledSlackDraft = updated
            }
        )
    }

    private func saveInlineSlackEdits(parsedAction: V2ParsedProposedAction?) {
        guard !savingSlackEdits,
              let pageID = model.notionPageID(for: item),
              var snapshot = parsedAction,
              let editedSlack = prefilledSlackDraft else { return }
        let targetItemID = item.id
        snapshot.kind = .slack(editedSlack)
        let paragraphs = snapshot.renderNotionParagraphs()
        guard !paragraphs.isEmpty else { return }

        savingSlackEdits = true
        Task {
            do {
                try await V2RevisionService.shared.saveProposedActionEdits(
                    pageID: pageID,
                    newParagraphs: paragraphs
                )
                await MainActor.run {
                    if item.id == targetItemID {
                        savingSlackEdits = false
                        baselineSlackDraft = editedSlack
                        chatStore.setPromotedAction(snapshot, pageID: pageID, taskID: targetItemID)
                        showToast("💬 Slack draft saved")
                    }
                }
                model.pullSinglePageNow(pageID: pageID)
            } catch {
                await MainActor.run {
                    if item.id == targetItemID {
                        savingSlackEdits = false
                        showToast("Couldn’t save Slack draft: \(V2PlainText.friendlyError(error))")
                    }
                }
            }
        }
    }

    private func emailDraftBinding(from parsed: V2ParsedProposedAction?) -> Binding<V2EditableEmailDraft>? {
        guard case let .email(initial) = parsed?.kind else { return nil }
        return Binding<V2EditableEmailDraft>(
            get: { (prefilledItemID == item.id ? prefilledEmailDraft : nil) ?? initial },
            set: { updated in
                if prefilledItemID != item.id || baselineEmailDraft == nil {
                    baselineEmailDraft = (prefilledItemID == item.id ? prefilledEmailDraft : nil) ?? initial
                }
                prefilledItemID = item.id
                prefilledEmailDraft = updated
            }
        )
    }

    private func saveInlineEmailEdits(parsedAction: V2ParsedProposedAction?) {
        guard !savingEmailEdits,
              let pageID = model.notionPageID(for: item),
              var snapshot = parsedAction,
              let editedEmail = prefilledEmailDraft else { return }
        let targetItemID = item.id
        snapshot.kind = .email(editedEmail)
        let paragraphs = snapshot.renderNotionParagraphs()
        guard !paragraphs.isEmpty else { return }

        savingEmailEdits = true
        Task {
            do {
                try await V2RevisionService.shared.saveProposedActionEdits(
                    pageID: pageID,
                    newParagraphs: paragraphs
                )
                await MainActor.run {
                    if item.id == targetItemID {
                        savingEmailEdits = false
                        baselineEmailDraft = editedEmail
                        chatStore.setPromotedAction(snapshot, pageID: pageID, taskID: targetItemID)
                        showToast("✉️ Email draft saved")
                    }
                }
                model.pullSinglePageNow(pageID: pageID)
            } catch {
                await MainActor.run {
                    if item.id == targetItemID {
                        savingEmailEdits = false
                        showToast("Couldn’t save draft: \(V2PlainText.friendlyError(error))")
                    }
                }
            }
        }
    }

    private func loadDirectSendContext() async {
        let sameItem = (prefilledItemID == item.id)
        let keepDirtyEmail = sameItem && isEmailDraftDirty
        let keepDirtySlack = sameItem && isSlackDraftDirty

        directSend.reset(for: item)
        slackSendError = nil
        if !sameItem {
            userEditedRecipients = false
            savingEmailEdits = false
            savingSlackEdits = false
        }

        let parsed = chatStore.resolvedAction(for: item, pageID: chatPageID) ?? V2DraftParser.parse(item: item)
        prefilledItemID = item.id
        if case let .slack(slack) = parsed?.kind {
            prefilledEmailDraft = nil
            baselineEmailDraft = nil
            if !keepDirtySlack {
                prefilledSlackDraft = slack
                baselineSlackDraft = slack
            }
            return
        }
        prefilledSlackDraft = nil
        baselineSlackDraft = nil

        guard case let .email(parsedEmail) = parsed?.kind else {
            if !keepDirtyEmail {
                prefilledEmailDraft = nil
                baselineEmailDraft = nil
            }
            return
        }
        let activeEmail: V2EditableEmailDraft
        if keepDirtyEmail, let existing = prefilledEmailDraft {
            activeEmail = existing
        } else {
            prefilledEmailDraft = parsedEmail
            baselineEmailDraft = parsedEmail
            activeEmail = parsedEmail
        }

        let currentItemID = item.id
        await directSend.loadGmail(
            item: item,
            record: model.records[item.id],
            currentDraft: activeEmail,
            isDirty: isEmailDraftDirty,
            userEditedRecipients: { userEditedRecipients },
            gmailAccount: gmailAccount
        ) { updated in
            if item.id == currentItemID {
                let wasClean = !isEmailDraftDirty
                prefilledItemID = currentItemID
                prefilledEmailDraft = updated
                if wasClean {
                    baselineEmailDraft = updated
                }
            }
        }
    }

    private func confirmDirectEmailSend(_ review: V2EmailConfirmation, originAgent: V2OriginAgent) {
        let targetItem = review.item
        let pageID = model.notionPageID(for: targetItem)
        let notionURL = model.notionPageURL(for: targetItem)?.absoluteString

        directSend.confirmSend(review, model: model) { delivered, _ in
            let finalText = V2DirectSendController.sentDecisionText(for: delivered.email.message)
            if let pageID {
                _ = try? await V2RevisionService.shared.recordDecision(
                    pageID: pageID,
                    decision: .sent,
                    agent: originAgent,
                    title: delivered.item.title,
                    notionURL: notionURL,
                    finalText: finalText
                )
            } else {
                _ = await V2RevisionService.shared.routeLocalOnlyDecision(
                    decision: .sent,
                    agent: originAgent,
                    taskID: delivered.item.id,
                    title: delivered.item.title,
                    text: finalText
                )
            }
            let latest = model.items.first(where: { $0.id == delivered.item.id }) ?? delivered.item
            if latest.status != .done && latest.status != .archived {
                onMarkDone(latest)
                showToast("✉️ Email sent · Moved to Done")
            } else {
                showToast("✉️ Email sent")
            }
        }
    }

    private func confirmDirectSlackSend(_ pending: V2SlackSendPending, originAgent: V2OriginAgent) {
        guard !sendingSlack else { return }
        let targetItem = pending.targetItem ?? item
        let pageID = model.notionPageID(for: targetItem)
        let notionURL = model.notionPageURL(for: targetItem)?.absoluteString
        sendingSlack = true
        slackSendError = nil

        Task {
            do {
                let receipt = try await V2SlackClient.shared.postDraft(
                    draft: pending.draft,
                    workspace: pending.workspace,
                    recipientEmail: nil
                )
                if item.id == targetItem.id {
                    sendingSlack = false
                    pendingSlackSend = nil
                }

                var summaryLines: [String] = []
                if let permalink = receipt.permalink, !permalink.isEmpty {
                    summaryLines.append("Permalink: \(permalink)")
                }
                summaryLines.append("Workspace: \(receipt.teamName)")
                summaryLines.append("Destination: \(receipt.destination)")
                let summaryText = summaryLines.joined(separator: "\n")

                if let pageID {
                    _ = try? await V2RevisionService.shared.recordDecision(
                        pageID: pageID,
                        decision: .sent,
                        agent: originAgent,
                        title: targetItem.title,
                        notionURL: notionURL,
                        finalText: summaryText,
                        customSentNotice: "Sent directly from TaskBoard to Slack. Do not send again."
                    )
                }

                if let entryID = pending.inlineEntryID, item.id == targetItem.id {
                    sentInlineEntryReceipts[entryID] = receipt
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
                        taskID: targetItem.id
                    )
                    showToast("💬 Sent to \(receipt.destination) in \(receipt.teamName)")
                } else {
                    let latest = model.items.first(where: { $0.id == targetItem.id }) ?? targetItem
                    if latest.status != .done && latest.status != .archived {
                        onMarkDone(latest)
                        showToast("💬 Sent to \(receipt.destination) · Moved to Done")
                    } else {
                        showToast("💬 Sent to \(receipt.destination)")
                    }
                }
            } catch {
                if item.id == targetItem.id {
                    sendingSlack = false
                    slackSendError = V2PlainText.friendlyError(error)
                }
            }
        }
    }

    private func performArchive() {
        if let onArchive {
            onArchive(item)
        } else {
            _ = model.archive(item)
        }
    }

    // MARK: - Live Gemini Chat & Change Orders (Shared with Full Detail View via V2CardChatStore)

    private var combinedRightPaneChatEntries: [V2ConversationEntry] {
        chatStore.mergedConversation(pageID: chatPageID, taskID: item.id)
    }

    @ViewBuilder
    private func rightPaneConversationSection(originAgent: V2OriginAgent) -> some View {
        let entries = combinedRightPaneChatEntries
        VStack(alignment: .leading, spacing: 14) {
            if loadingChatHistory && entries.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Loading chat…")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textSecondary)
                }
            }

            if entries.isEmpty && !loadingChatHistory && !sendingChat {
                Text("Ask Gemini a question about this task, tweak the draft, or request changes from agents below.")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textTertiary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
            } else {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(entries) { entry in
                        rightPaneConversationBubble(entry, defaultAgentName: originAgent.name)
                    }

                    if sendingChat {
                        HStack(alignment: .center, spacing: 8) {
                            V2ChatSpeakerAvatarView(speakerName: "Gemini", size: 22)
                            HStack(spacing: 7) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(V2Theme.focusBlue)
                                Text(sendingChatLabel)
                                    .font(V2Theme.micro)
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rightPaneConversationBubble(_ entry: V2ConversationEntry, defaultAgentName: String) -> some View {
        switch entry.kind {
        case let .alexDecision(label, text):
            let cleanText = V2PlainText.humanize(text)
            HStack {
                Spacer(minLength: 42)
                VStack(alignment: .trailing, spacing: 4) {
                    VStack(alignment: .leading, spacing: 5) {
                        if !label.isEmpty && label.lowercased() != "message" && label.lowercased() != "note" {
                            Text(V2PlainText.friendlyDecisionBadge(label))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                        }
                        if !cleanText.isEmpty {
                            Text(cleanText)
                                .font(.system(size: 13))
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))

                    if let ts = entry.timestampLabel {
                        Text("You · \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }
            }

        case let .agentMessage(agentName, text):
            let extracted = V2ChatContentParser.extractChatContent(from: text, entryID: entry.id)
            let isGemini = agentName.lowercased().contains("gemini")
            let displayName = isGemini ? "Gemini" : V2PlainText.friendlyAgentName(agentName.isEmpty ? defaultAgentName : agentName)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    V2ChatSpeakerAvatarView(speakerName: displayName, modelHint: agentName, size: 22)
                    Text(displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if let ts = entry.timestampLabel {
                        Text("· \(ts)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(extracted.prose.isEmpty ? text : extracted.prose, forType: .string)
                        copiedChatEntryID = entry.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            if copiedChatEntryID == entry.id { copiedChatEntryID = nil }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copiedChatEntryID == entry.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(copiedChatEntryID == entry.id ? "Copied" : "Copy")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(copiedChatEntryID == entry.id ? V2Theme.doneGreen : V2Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 9) {
                    if !extracted.prose.isEmpty {
                        V2StructuredChatBody(rawProse: extracted.prose, agentName: displayName, compact: true)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                    if let inlineDraft = extracted.interactiveDraft {
                        rightPaneInlineDraftPill(entryID: entry.id, initialDraft: inlineDraft)
                    } else if let snippet = extracted.snippetDraft {
                        V2CopyableDraftSnippetCard(snippet: snippet) { toast in
                            showToast(toast)
                        }
                    }
                }
                .padding(.leading, 29)
            }

        case let .systemRow(text):
            HStack(spacing: 7) {
                Rectangle().fill(V2Theme.border).frame(height: 1).frame(maxWidth: 20)
                Text(V2PlainText.humanize(text))
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(V2Theme.border).frame(height: 1)
            }
            .padding(.vertical, 2)

        case let .agentQuestion(q):
            let qAgent = V2PlainText.friendlyAgentName(q.agentName ?? defaultAgentName)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    V2ChatSpeakerAvatarView(speakerName: qAgent, modelHint: q.agentName, size: 22)
                    Text(qAgent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(V2PlainText.humanize(q.question))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !q.options.isEmpty {
                        Button("Answer in full view ->") {
                            onOpenFullDetail()
                        }
                        .buttonStyle(.plain)
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.focusBlue)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                .padding(.leading, 29)
            }
        }
    }

    @ViewBuilder
    private func rightPaneInlineDraftPill(entryID: String, initialDraft: V2InlineChatDraft) -> some View {
        let effective = inlineDraftOverrides[entryID] ?? initialDraft
        switch effective {
        case let .email(email):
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
            let hasMailAccount = (gmailAccount != nil || outlookAccount != nil)
            let canSendEmail = hasMailAccount
                && !latestEmail.validToAddresses.isEmpty
                && !latestEmail.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !latestEmail.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    V2SourceIconView(.gmail, size: 12)
                    Text("Email draft")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer()
                    V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(latestEmail.clipboardText, forType: .string)
                        showToast("✉️ Email draft copied")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("To")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 40, alignment: .leading)
                        TextField("recipient@example.com", text: toBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                    }
                    HStack(spacing: 6) {
                        Text("Subj")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 40, alignment: .leading)
                        TextField("Subject", text: subjectBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                    }
                }
                V2GrowingTextEditor(
                    text: bodyBinding,
                    minHeight: 62,
                    isEnabled: !directSend.sending,
                    focusNonce: 0
                )
                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    if hasMailAccount {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Preparing…" : "Send email",
                            systemImage: "paperplane.fill",
                            disabled: !canSendEmail || directSend.preparing || directSend.sending
                        ) {
                            directSend.prepare(item: item, draft: latestEmail, gmailAccount: gmailAccount, model: model)
                        }
                    } else {
                        V2SecondaryButton(title: "Connect email", systemImage: "envelope.badge", compact: true) {
                            directSend.showGmailSettings = true
                        }
                    }
                    V2GhostButton(title: "Apply to draft", systemImage: "checkmark.circle", compact: true) {
                        let promoted = chatStore.promoteInlineDraft(
                            .email(latestEmail),
                            for: item,
                            pageID: chatPageID,
                            model: model,
                            persistToNotion: true
                        )
                        if case let .email(updated) = promoted.kind {
                            prefilledItemID = item.id
                            prefilledEmailDraft = updated
                            baselineEmailDraft = updated
                            prefilledSlackDraft = nil
                            baselineSlackDraft = nil
                        }
                        showToast("✉️ Applied to Action card")
                    }
                }
            }
            .padding(11)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))

        case let .slack(slack):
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
            let primaryIsSlack: Bool = {
                if case .slack = (chatStore.resolvedAction(for: item, pageID: chatPageID) ?? V2DraftParser.parse(item: item))?.kind {
                    return true
                }
                return false
            }()

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    V2SourceIconView(.slack, size: 12)
                    Text("Slack draft")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    if !latestSlack.displayHeader.isEmpty {
                        Text("· \(latestSlack.displayHeader)")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(latestSlack.clipboardText, forType: .string)
                        showToast("💬 Slack draft copied")
                    }
                }

                if let receipt = sentInlineEntryReceipts[entryID] {
                    V2SlackReceiptCard(receipt: receipt)
                } else {
                    V2GrowingTextEditor(
                        text: bodyBinding,
                        minHeight: 60,
                        isEnabled: !sendingSlack,
                        focusNonce: 0
                    )

                    V2FlowLayout(spacing: 6, lineSpacing: 6) {
                        if let ws = usableWS {
                            V2PrimaryButton(
                                title: sendingSlack ? "Sending…" : "Send Slack to \(destLabel)",
                                systemImage: "bubble.left.fill",
                                disabled: sendingSlack || latestSlack.clipboardText.isEmpty
                            ) {
                                slackSendError = nil
                                pendingSlackSend = V2SlackSendPending(
                                    draft: latestSlack,
                                    workspace: ws,
                                    targetItem: item,
                                    isSideDraft: !primaryIsSlack,
                                    inlineEntryID: entryID
                                )
                            }
                            .help("Review and send straight to \(ws.teamName) Slack")
                        } else {
                            let wsLabel = resolvedWS.displayName
                            V2SecondaryButton(
                                title: "Copy & open \(wsLabel)",
                                systemImage: "arrow.up.right.square",
                                compact: true
                            ) {
                                let person = model.records[item.id]?.input.person
                                V2SlackOpenHelper.copyAndOpen(draft: latestSlack, item: item, person: person, onToast: showToast)
                            }
                        }

                        if usableWS != nil {
                            V2SecondaryButton(
                                title: "Copy & open",
                                systemImage: "doc.on.clipboard",
                                compact: true
                            ) {
                                let person = model.records[item.id]?.input.person
                                V2SlackOpenHelper.copyAndOpen(draft: latestSlack, item: item, person: person, onToast: showToast)
                            }
                        }

                        V2GhostButton(title: "Apply to draft", systemImage: "checkmark.circle", compact: true) {
                            let promoted = chatStore.promoteInlineDraft(
                                .slack(latestSlack),
                                for: item,
                                pageID: chatPageID,
                                model: model,
                                persistToNotion: true
                            )
                            if case let .slack(updated) = promoted.kind {
                                prefilledItemID = item.id
                                prefilledSlackDraft = updated
                                baselineSlackDraft = updated
                                prefilledEmailDraft = nil
                                baselineEmailDraft = nil
                            }
                            showToast("💬 Applied to Action card")
                        }
                    }
                }
            }
            .padding(11)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        }
    }

    private func rightPaneChatComposer(
        notionPageID: String?,
        notionURL: String?,
        originAgent: V2OriginAgent
    ) -> some View {
        let draftBinding = chatStore.draftBinding(pageID: notionPageID, taskID: item.id)
        let currentDraft = draftBinding.wrappedValue
        let hasText = !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Never block typing or queueing follow-up messages while Gemini is replying!
        let canSend = hasText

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
                            isFocused: $chatComposerFocused,
                            focusNonce: chatFocusNonce,
                            isEnabled: true,
                            minHeight: 34,
                            maxHeight: 120,
                            measuredHeight: $chatComposerHeight,
                            onSubmit: {
                                if !chatStore.draftText(pageID: notionPageID, taskID: item.id)
                                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    sendRightPaneChatMessage(pageID: notionPageID, notionURL: notionURL, agent: originAgent)
                                }
                            }
                        )
                        .frame(height: chatComposerHeight)

                        if currentDraft.isEmpty {
                            Text(
                                chatTaggedAgent != nil
                                    ? "Message @\(chatTaggedAgent!.displayName)…"
                                    : (sendingChat ? "Send another message (queues right after Gemini)…" : "Message Gemini or ask for changes…")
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
                            sendRightPaneChatMessage(pageID: notionPageID, notionURL: notionURL, agent: originAgent)
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(canSend ? V2Theme.primaryFill : V2Theme.surface)
                                .overlay(Circle().strokeBorder(canSend ? Color.clear : V2Theme.border, lineWidth: 1))
                                .frame(width: 28, height: 28)
                            if sendingChat && !hasText {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(V2Theme.textSecondary)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(canSend ? V2Theme.primaryForeground : V2Theme.textTertiary)
                            }
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .padding(.bottom, 3)
                    .help(sendingChat ? "Queue another message right after Gemini's reply (Enter)" : "Chat with Gemini · delegates change orders to Chief of Staff (Enter · Shift+Enter for new line)")
                }

                HStack(spacing: 6) {
                    Button {
                        V2SharedAgentRoster.shared.loadIfNeeded()
                        showChatAgentPicker.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "at")
                                .font(.system(size: 10, weight: .semibold))
                            Text(chatTaggedAgent?.displayName ?? "Agent")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(chatTaggedAgent != nil ? V2Theme.focusBlue : V2Theme.textTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(chatTaggedAgent != nil ? V2Theme.focusBlue.opacity(0.4) : V2Theme.border, lineWidth: 1))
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
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Task / Client")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle((chatTaggedTask != nil || chatTaggedClient != nil) ? V2Theme.textPrimary : V2Theme.textTertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder((chatTaggedTask != nil || chatTaggedClient != nil) ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Reference another task or client in this chat")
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
            .padding(.vertical, 5)
            .background(
                V2Theme.surface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        chatComposerFocused ? V2Theme.focusBlue.opacity(0.85) : V2Theme.borderStrong,
                        lineWidth: chatComposerFocused ? 1.25 : 1
                    )
            )
        }
    }

    private func loadRightPaneConversation() async {
        inlineDraftOverrides = [:]
        sentInlineEntryReceipts = [:]
        guard let pageID = model.notionPageID(for: item) else {
            return
        }
        _ = await chatStore.loadInspection(pageID: pageID, taskID: item.id, forceRefresh: false)
    }

    private func buildRightPaneChatSnapshot() -> V2TaskChatSnapshot {
        let record = model.records[item.id]
        let dueStr: String? = item.due.map {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: $0)
        }
        let insp = chatStore.inspection(pageID: chatPageID, taskID: item.id)
        let threadSummary = (insp?.messages ?? []).suffix(6).map { msg -> String in
            let who = msg.role == .agentReply ? "Agent" : "Alex"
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
            proposedAction: insp?.proposedActionText ?? record?.input.proposedAction ?? item.proposedAction,
            notionThreadSummary: threadSummary.isEmpty ? nil : threadSummary
        )
    }

    private func sendRightPaneChatMessage(pageID: String?, notionURL: String?, agent: V2OriginAgent) {
        let rawDraft = chatStore.draftText(pageID: pageID, taskID: item.id)
        let trimmed = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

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

        let snapshot = buildRightPaneChatSnapshot()
        chatStore.setDraftText("", pageID: pageID, taskID: item.id)
        chatComposerText = ""
        chatTaggedAgent = nil
        chatTaggedTask = nil
        chatTaggedClient = nil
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
        ) { _, _, toast in
            showToast(toast)
        }
    }

    // MARK: - Details Tab Metadata Card

    @ViewBuilder
    private func metadataCard(notionURL: URL?, record: TaskRecord?, originAgent: V2OriginAgent, kind: TaskKind) -> some View {
        let client = item.client?.trimmingCharacters(in: .whitespacesAndNewlines)
        let person = model.person(for: item)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let due = V2TextHelpers.dueDisplay(item)
        let pickedUp = V2TextHelpers.firstPickedUpLabel(item: item, record: record)
        let hasLinks = item.url != nil || notionURL != nil

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                infoRow("Status", value: V2Theme.statusShortLabel(item.status))
                infoRow("Client", value: (client?.isEmpty == false ? client! : "-"))
                infoRow("Person", value: (person?.isEmpty == false ? person! : "-"))
                infoRow("Agent", value: V2PlainText.friendlyAgentName(originAgent.name))
                infoRow("Type", value: kind.label)
                infoRow("Source", value: item.displayOrigin.label)
                infoRow("Due", value: due?.label ?? "-", tint: due?.isOverdue == true ? V2Theme.overdueRed : V2Theme.textPrimary)
                infoRow("Added", value: pickedUp ?? "-", tint: V2Theme.textSecondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))

            if let sourceContext = V2SourceContext.resolve(
                item: item,
                record: record,
                rawProposedAction: nil,
                notionURL: notionURL
            ) {
                V2SourceContextBar(context: sourceContext, compact: true)
            }

            if hasLinks {
                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    if let url = item.url, url != notionURL {
                        V2LinkPill(url: url, label: "Open original")
                    }
                    if let notionURL {
                        V2LinkPill(url: notionURL, label: "Open in Notion")
                    }
                }
            }
        }
    }

    private func infoRow(_ label: String, value: String, tint: Color = V2Theme.textPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 66, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func showToast(_ text: String) {
        withAnimation(V2Theme.snappy) { copiedToast = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            withAnimation(V2Theme.snappy) {
                if copiedToast == text { copiedToast = nil }
            }
        }
    }
}
#endif
