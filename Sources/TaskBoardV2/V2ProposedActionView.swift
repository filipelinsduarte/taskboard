#if os(macOS)
import AppKit
import Shared
import SwiftUI

enum V2FeedbackTone: Equatable {
    case success
    case neutral
    case warning
    case destructive
}

struct V2FeedbackPillState: Equatable {
    let text: String
    let tone: V2FeedbackTone
}

/// Renders the task's `## Proposed action` cleanly in the Grok aesthetic.
/// Supports inline email editing right inside `V2RightPane` when `emailDraftBinding` is provided.
struct V2ProposedActionView: View {
    let item: TodoItem
    var parsedActionOverride: V2ParsedProposedAction? = nil
    var compact: Bool = false
    var emailDraftBinding: Binding<V2EditableEmailDraft>? = nil
    var isEmailDirty: Bool = false
    var isSavingEmail: Bool = false
    var canSaveEmailToNotion: Bool = false
    var onSaveEmail: (() -> Void)? = nil
    var onResetEmail: (() -> Void)? = nil
    var onRecipientEdited: (() -> Void)? = nil
    var slackDraftBinding: Binding<V2EditableSlackDraft>? = nil
    var isSlackDirty: Bool = false
    var isSavingSlack: Bool = false
    var canSaveSlackToNotion: Bool = false
    var onSaveSlack: (() -> Void)? = nil
    var onResetSlack: (() -> Void)? = nil
    var onSwitchChannel: ((V2DraftChannel) -> Void)? = nil
    var onCopied: ((String) -> Void)? = nil

    private var taskSnapshot: V2TaskChatSnapshot {
        V2TaskChatSnapshot(
            title: item.title,
            status: V2Theme.statusShortLabel(item.status),
            origin: item.displayOrigin.label,
            kind: item.kind.label,
            client: item.client,
            person: nil,
            due: V2TextHelpers.dueDisplay(item)?.label,
            sourceURL: item.urlString,
            notes: item.notes,
            proposedAction: item.proposedAction,
            notionThreadSummary: nil
        )
    }

    @State private var compactContextExpanded = false
    @State private var channelRefreshNonce = 0
    @State private var showCcField = false
    @State private var toFieldText = ""
    @State private var ccFieldText = ""
    @State private var syncedEditorItemID = ""
    @State private var editingCompactSlackChannel = false

    var body: some View {
        let _ = channelRefreshNonce
        let parsedAction = parsedActionOverride ?? V2DraftParser.parse(item: item)
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
            if let parsedAction {
                let showSummary = !parsedAction.actionSummary.isEmpty
                    && !V2StructuredPlanParser.isBoilerplateActionSummary(parsedAction.actionSummary)

                if !parsedAction.agentTake.isEmpty {
                    V2AgentTakeCard(points: parsedAction.agentTake, compact: compact)
                }

                if showSummary {
                    let parsed = V2TextHelpers.links(in: parsedAction.actionSummary)
                    let displaySummary = V2PlainText.humanizePreservingMarkdown(parsed.text)
                    let isTimingNote = V2DraftParser.isFollowUpTimingNote(parsedAction.actionSummary)
                    if isTimingNote {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 5) {
                                Image(systemName: "clock")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.statusColor(.waiting))
                                labelHeader("FOLLOW-UP TIMING")
                            }
                            if !displaySummary.isEmpty {
                                Text(V2RichMarkdownParser.inlineAttributed(displaySummary))
                                    .font(.system(size: compact ? 12.5 : 13.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            linkPills(parsed.urls)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.statusColor(.waiting).opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(V2Theme.statusColor(.waiting).opacity(0.28), lineWidth: 1)
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            labelHeader("SUGGESTED ACTION")
                            if !displaySummary.isEmpty {
                                Text(V2RichMarkdownParser.inlineAttributed(displaySummary))
                                    .font(.system(size: compact ? 13.5 : 14.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            linkPills(parsed.urls)
                        }
                    }
                }

                switch parsedAction.kind {
                case let .email(email):
                    if let emailDraftBinding, item.emailDraftState?.receipt == nil {
                        compactEditableEmailCard(emailBinding: emailDraftBinding)
                    } else {
                        compactEmailCard(email, receipt: item.emailDraftState?.receipt)
                    }
                case let .slack(slack):
                    if let slackDraftBinding {
                        compactEditableSlackCard(slackBinding: slackDraftBinding)
                    } else {
                        compactSlackCard(slack)
                    }
                case let .ambiguous(ambiguous):
                    VStack(alignment: .leading, spacing: 8) {
                        V2AmbiguousChannelBanner(
                            onTreatAsSlack: {
                                if let onSwitchChannel {
                                    onSwitchChannel(.slack)
                                } else {
                                    V2ChannelChoiceStore.setChoice(.slack, for: item.id)
                                    channelRefreshNonce += 1
                                }
                            },
                            onTreatAsEmail: {
                                if let onSwitchChannel {
                                    onSwitchChannel(.email)
                                } else {
                                    V2ChannelChoiceStore.setChoice(.email, for: item.id)
                                    channelRefreshNonce += 1
                                }
                            }
                        )
                        Text(ambiguous.body)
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
                case let .plain(text):
                    if !showSummary || text != parsedAction.actionSummary {
                        let structured = V2StructuredPlanParser.parse(
                            rawText: text,
                            stripAgentTake: !parsedAction.agentTake.isEmpty,
                            stripActionSummary: showSummary
                        )
                        V2StructuredPlainPlanCards(
                            plan: structured,
                            item: item,
                            agentName: nil,
                            compact: compact,
                            showSectionHeadings: true,
                            onCopied: onCopied
                        )
                    }
                }

                if !parsedAction.nextSteps.isEmpty, case .plain = parsedAction.kind {
                    // Structured plain cards already extract and deduplicate steps cleanly.
                } else if !parsedAction.nextSteps.isEmpty {
                    V2NextStepsCard(steps: parsedAction.nextSteps, compact: compact)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    labelHeader("SUGGESTED ACTION")
                    Text("No suggested action yet.")
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }
        }
        .onChange(of: item.id) {
            compactContextExpanded = false
            showCcField = false
            syncedEditorItemID = ""
        }
    }

    private func compactEditableEmailCard(emailBinding: Binding<V2EditableEmailDraft>) -> some View {
        let email = emailBinding.wrappedValue
        let cachedResolution = V2RecipientResolver.shared.cached(for: item.id)
        let effectiveContext = cachedResolution?.context ?? V2ThreadContextSummary.fromDraft(email)
        let hasCc = !email.ccLine.isEmpty || showCcField

        let toTextBinding = Binding<String>(
            get: {
                if syncedEditorItemID == item.id {
                    return toFieldText
                }
                if !email.toLine.isEmpty { return email.toLine }
                if let resolved = cachedResolution?.to, !resolved.isEmpty {
                    return resolved.joined(separator: ", ")
                }
                return ""
            },
            set: { newValue in
                if syncedEditorItemID != item.id {
                    ccFieldText = email.ccLine
                }
                syncedEditorItemID = item.id
                toFieldText = newValue
                let parsed = V2DraftParser.parseRecipients(newValue)
                if !parsed.isEmpty {
                    emailBinding.wrappedValue.to = parsed
                } else {
                    let parts = newValue
                        .split(whereSeparator: { $0 == "," || $0 == ";" })
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    emailBinding.wrappedValue.to = parts
                }
                onRecipientEdited?()
            }
        )

        let ccTextBinding = Binding<String>(
            get: {
                syncedEditorItemID == item.id ? ccFieldText : email.ccLine
            },
            set: { newValue in
                if syncedEditorItemID != item.id {
                    if !email.toLine.isEmpty {
                        toFieldText = email.toLine
                    } else if let resolved = cachedResolution?.to, !resolved.isEmpty {
                        toFieldText = resolved.joined(separator: ", ")
                    } else {
                        toFieldText = ""
                    }
                }
                syncedEditorItemID = item.id
                ccFieldText = newValue
                let parsed = V2DraftParser.parseRecipients(newValue)
                if !parsed.isEmpty {
                    emailBinding.wrappedValue.cc = parsed
                } else {
                    let parts = newValue
                        .split(whereSeparator: { $0 == "," || $0 == ";" })
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    emailBinding.wrappedValue.cc = parts
                }
                onRecipientEdited?()
            }
        )

        let subjectBinding = Binding<String>(
            get: { emailBinding.wrappedValue.subject },
            set: { emailBinding.wrappedValue.subject = $0 }
        )

        let bodyBinding = Binding<String>(
            get: { emailBinding.wrappedValue.body },
            set: { emailBinding.wrappedValue.body = $0 }
        )

        return VStack(alignment: .leading, spacing: 10) {
            // Card header
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    V2SourceIconView(.gmail, size: 14)
                    Text("✉️ Email draft")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                }

                if isEmailDirty {
                    Text("Edited")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.36), lineWidth: 1))
                }

                Spacer(minLength: 4)

                if isEmailDirty {
                    if canSaveEmailToNotion, let onSaveEmail {
                        V2SecondaryButton(
                            title: isSavingEmail ? "Saving…" : "Save",
                            systemImage: "square.and.arrow.down",
                            compact: true,
                            disabled: isSavingEmail
                        ) {
                            onSaveEmail()
                        }
                        .help("Save your edited email draft back to Notion")
                    }
                    if let onResetEmail {
                        Button {
                            syncedEditorItemID = ""
                            onResetEmail()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(5)
                                .background(V2Theme.surfaceRaised, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSavingEmail)
                        .help("Revert unsaved edits")
                    }
                }

                if let onSwitchChannel {
                    V2GhostButton(title: "Slack", systemImage: "bubble.left", compact: true, disabled: isSavingEmail) {
                        onSwitchChannel(.slack)
                    }
                    .help("Switch this draft to Slack instead of email")
                }

                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(email.clipboardText, forType: .string)
                    onCopied?("✉️ Email draft copied")
                }
            }

            if let effectiveContext {
                V2FollowingUpContextBox(
                    context: effectiveContext,
                    isExpanded: $compactContextExpanded,
                    compact: true
                )
            }

            // Editable To / Cc / Subject rows
            VStack(alignment: .leading, spacing: 6) {
                if email.fromAddress.caseInsensitiveCompare(GmailIdentity.preferredFrom) != .orderedSame {
                    metaRow("From", value: email.fromAddress)
                }

                HStack(alignment: .center, spacing: 8) {
                    Text("To")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 48, alignment: .leading)
                    TextField("recipient@company.com", text: toTextBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .disabled(isSavingEmail)
                    if !hasCc {
                        Button("+ Cc") {
                            withAnimation(V2Theme.snappy) { showCcField = true }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                    }
                }

                if email.validToAddresses.isEmpty && toTextBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(V2DirectSendController.missingRecipientMessage)
                            .font(V2Theme.micro)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(V2Theme.revisionOrange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.28), lineWidth: 1))
                }

                if hasCc {
                    HStack(alignment: .center, spacing: 8) {
                        Text("Cc")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 48, alignment: .leading)
                        TextField("cc@company.com", text: ccTextBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                            .disabled(isSavingEmail)
                    }
                }

                HStack(alignment: .center, spacing: 8) {
                    Text("Subject")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 48, alignment: .leading)
                    TextField("Email subject", text: subjectBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .disabled(isSavingEmail)
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Interactive 2-column fill-in table (updates draft live + Regenerate CTA) whenever placeholders exist
            V2PlaceholderFillerCard(
                itemID: item.id,
                taskSnapshot: taskSnapshot,
                isSlack: false,
                subject: subjectBinding,
                bodyText: bodyBinding,
                compact: true,
                isDisabled: isSavingEmail,
                onRegenerated: { toast in
                    onCopied?(toast)
                }
            )

            // Native auto-growing email body editor right inside the right-side drawer
            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 155,
                isEnabled: !isSavingEmail,
                focusNonce: 0
            )
            .padding(.horizontal, -4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(
            V2Theme.cardShape.strokeBorder(
                isEmailDirty ? V2Theme.focusBlue.opacity(0.45) : V2Theme.border,
                lineWidth: isEmailDirty ? 1.2 : 1
            )
        )
        .onAppear {
            syncRecipientFields(from: email, cachedResolution: cachedResolution)
        }
        .onChange(of: email.toLine) { _, newLine in
            if !isEmailDirty && toFieldText != newLine {
                syncedEditorItemID = item.id
                toFieldText = newLine
            }
        }
        .onChange(of: email.ccLine) { _, newLine in
            if !isEmailDirty && ccFieldText != newLine {
                syncedEditorItemID = item.id
                ccFieldText = newLine
            }
        }
    }

    private func syncRecipientFields(
        from email: V2EditableEmailDraft,
        cachedResolution: V2RecipientResolution?
    ) {
        syncedEditorItemID = item.id
        if !email.toLine.isEmpty {
            toFieldText = email.toLine
        } else if let resolved = cachedResolution?.to, !resolved.isEmpty {
            toFieldText = resolved.joined(separator: ", ")
        } else {
            toFieldText = ""
        }
        ccFieldText = email.ccLine
    }

    private func compactEmailCard(_ email: V2EditableEmailDraft, receipt: EmailDraftReceipt?) -> some View {
        let cachedResolution = V2RecipientResolver.shared.cached(for: item.id)
        let effectiveContext = cachedResolution?.context ?? V2ThreadContextSummary.fromDraft(email)
        let displayTo: String = {
            if !email.toLine.isEmpty { return email.toLine }
            if let resolved = cachedResolution?.to, !resolved.isEmpty {
                return resolved.joined(separator: ", ")
            }
            return ""
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    V2SourceIconView(.gmail, size: 14)
                    Text("✉️ Email draft")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                }
                if let receipt {
                    V2Chip(
                        text: V2DirectSendController.localSentLabel(receipt.at),
                        color: V2Theme.doneGreen,
                        background: V2Theme.doneGreen.opacity(0.13),
                        border: V2Theme.doneGreen.opacity(0.30),
                        systemImage: "checkmark.circle.fill"
                    )
                }
                Spacer()
                if receipt == nil, let onSwitchChannel {
                    V2GhostButton(title: "Slack", systemImage: "bubble.left", compact: true, disabled: isSavingEmail) {
                        onSwitchChannel(.slack)
                    }
                    .help("Switch this draft to Slack instead of email")
                }

                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(email.clipboardText, forType: .string)
                    onCopied?("✉️ Email draft copied")
                }
            }

            if let effectiveContext {
                V2FollowingUpContextBox(
                    context: effectiveContext,
                    isExpanded: $compactContextExpanded,
                    compact: true
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                if email.fromAddress.caseInsensitiveCompare(GmailIdentity.preferredFrom) != .orderedSame {
                    metaRow("From", value: email.fromAddress)
                }
                if !displayTo.isEmpty {
                    metaRow("To", value: displayTo)
                } else if receipt == nil {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(V2DirectSendController.missingRecipientMessage)
                            .font(V2Theme.micro)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(V2Theme.revisionOrange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.28), lineWidth: 1))
                }
                if !email.ccLine.isEmpty { metaRow("Cc", value: email.ccLine) }
                if !email.bccLine.isEmpty { metaRow("Bcc", value: email.bccLine) }
                if !email.subject.isEmpty { metaRow("Subject", value: email.subject) }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            Text(email.body)
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func compactEditableSlackCard(slackBinding: Binding<V2EditableSlackDraft>) -> some View {
        let slack = slackBinding.wrappedValue
        let headerDest = slack.displayHeader.isEmpty ? slack.channel : slack.displayHeader

        let channelBinding = Binding<String>(
            get: { slackBinding.wrappedValue.channel },
            set: { newValue in
                var copy = slackBinding.wrappedValue
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != copy.channel.trimmingCharacters(in: .whitespacesAndNewlines) {
                    copy.channelID = nil
                    copy.channelName = nil
                    copy.recipientName = nil
                    copy.threadTS = nil
                    copy.slackLink = nil
                    copy.threadNote = nil
                }
                copy.channel = newValue
                slackBinding.wrappedValue = copy
            }
        )

        let bodyBinding = Binding<String>(
            get: { slackBinding.wrappedValue.body },
            set: { slackBinding.wrappedValue.body = $0 }
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    V2SourceIconView(.slack, size: 14)
                    Text("💬 Slack draft")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                }

                if isSlackDirty {
                    Text("Edited")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(V2Theme.focusBlue)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(V2Theme.focusBlue.opacity(0.36), lineWidth: 1))
                }

                Spacer(minLength: 4)

                if isSlackDirty {
                    if canSaveSlackToNotion, let onSaveSlack {
                        V2SecondaryButton(
                            title: isSavingSlack ? "Saving…" : "Save",
                            systemImage: "square.and.arrow.down",
                            compact: true,
                            disabled: isSavingSlack
                        ) {
                            onSaveSlack()
                        }
                        .help("Save your edited Slack draft back to Notion")
                    }
                    if let onResetSlack {
                        Button {
                            editingCompactSlackChannel = false
                            onResetSlack()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(5)
                                .background(V2Theme.surfaceRaised, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSavingSlack)
                        .help("Revert unsaved Slack edits")
                    }
                }

                if let onSwitchChannel {
                    V2GhostButton(title: "Email", systemImage: "envelope", compact: true, disabled: isSavingSlack) {
                        onSwitchChannel(.email)
                    }
                    .help("Switch this draft to Email (Gmail) instead of Slack")
                }

                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(slackBinding.wrappedValue.clipboardText, forType: .string)
                    onCopied?("💬 Slack draft copied")
                }
            }

            // Editable Channel / DM target row
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Channel")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 56, alignment: .leading)

                    if editingCompactSlackChannel {
                        TextField("#channel or @person", text: channelBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                            .disabled(isSavingSlack)
                            .onSubmit { editingCompactSlackChannel = false }
                        V2GhostButton(title: "Done", compact: true) {
                            editingCompactSlackChannel = false
                        }
                    } else {
                        let chipLabel = headerDest.isEmpty ? "Pick a channel or person" : headerDest
                        Button {
                            editingCompactSlackChannel = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: chipLabel.hasPrefix("#") ? "number" : "person.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(chipLabel)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "pencil")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .foregroundStyle(headerDest.isEmpty ? V2Theme.textTertiary : V2Theme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(V2Theme.surfaceRaised, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Click to change channel or person")
                        Spacer(minLength: 0)
                    }
                }

                if !slack.workspace.isEmpty {
                    metaRow("Workspace", value: slack.workspace)
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Interactive 2-column fill-in table (updates Slack draft live + Regenerate CTA) whenever placeholders exist
            V2PlaceholderFillerCard(
                itemID: item.id,
                taskSnapshot: taskSnapshot,
                isSlack: true,
                subject: .constant(""),
                bodyText: bodyBinding,
                compact: true,
                isDisabled: isSavingSlack,
                onRegenerated: { toast in
                    onCopied?(toast)
                }
            )

            // Native auto-growing Slack body editor right inside the right-side drawer
            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 135,
                isEnabled: !isSavingSlack,
                focusNonce: 0
            )
            .padding(.horizontal, -4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(
            V2Theme.cardShape.strokeBorder(
                isSlackDirty ? V2Theme.focusBlue.opacity(0.45) : V2Theme.border,
                lineWidth: isSlackDirty ? 1.2 : 1
            )
        )
        .onChange(of: item.id) {
            editingCompactSlackChannel = false
        }
    }

    private func compactSlackCard(_ slack: V2EditableSlackDraft) -> some View {
        let headerDest = slack.displayHeader.isEmpty ? slack.channel : slack.displayHeader
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    V2SourceIconView(.slack, size: 14)
                    Text("💬 Slack draft")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                }
                Spacer()
                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(slack.clipboardText, forType: .string)
                    onCopied?("💬 Slack draft copied")
                }
            }

            if !slack.workspace.isEmpty || !headerDest.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !headerDest.isEmpty { metaRow("Channel", value: headerDest) }
                    if !slack.workspace.isEmpty { metaRow("Workspace", value: slack.workspace) }
                }
                Rectangle().fill(V2Theme.border).frame(height: 1)
            }

            Text(slack.body)
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func metaRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func linkPills(_ urls: [URL]) -> some View {
        if !urls.isEmpty {
            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(urls, id: \.self) { url in
                    V2LinkPill(url: url)
                }
            }
        }
    }

    private func labelHeader(_ title: String) -> some View {
        Text(title)
            .font(V2Theme.sectionHeader)
            .tracking(0.6)
            .foregroundStyle(V2Theme.textTertiary)
    }
}

// MARK: - Editable Detail View Draft & Proposed Action Section

/// Full Grok-style editable draft card (Email & Slack) and inline-editable non-draft proposed action.
/// Email drafts support direct Gmail delivery after confirmation plus secondary "Hand back to agent".
/// Slack drafts disable direct Send ("Slack sending coming soon") and hand back to the originating agent.
@MainActor
struct V2EditableProposedActionSection<SideRailTop: View, SideRailBottom: View>: View {
    let item: TodoItem
    @Binding var draftAction: V2ParsedProposedAction?
    let classification: V2ActionClassification
    @Binding var decisionAnswerText: String
    let isDirty: Bool
    let hasNotionPage: Bool
    var notionPageID: String? = nil
    let originAgent: V2OriginAgent
    let gmailAccount: String?
    let directSend: V2DirectSendController
    let isSavingEdits: Bool
    let isSubmittingDecision: Bool
    let feedbackPill: V2FeedbackPillState?
    let onSaveEdits: () -> Void
    let onDirectSendEmail: () -> Void
    let onHandBack: () -> Void
    let onRequestStripeConfirm: (V2ActionStep) -> Void
    let onRequestMultiStepConfirm: ([V2ActionStep]) -> Void
    let onApproveSingleStep: (V2ActionStep) -> Void
    let onSendDecisionAnswer: (String) -> Void
    let onChooseChannel: (V2DraftChannel) -> Void
    let onMarkDone: () -> Void
    var onArchive: (() -> Void)? = nil
    let onOpenGmailSettings: () -> Void
    let onRetryGmail: () -> Void
    let onRevise: () -> Void
    let onDiscard: () -> Void
    let onCopied: (String) -> Void
    var onRecipientEdited: () -> Void = {}
    var liveStatus: V2LiveCardStatus = .empty
    var optimisticAnswers: [String: String] = [:]
    var slackReceipt: V2SlackSentReceipt? = nil
    var slackSendError: String? = nil
    var approvedAt: Date? = nil
    var onSelectAgentQuestionOption: ((V2AgentQuestion, V2AgentQuestionOption) -> Void)? = nil
    var onRequestDirectSlackSend: ((V2EditableSlackDraft, V2SlackWorkspaceRecord) -> Void)? = nil
    var onOpenSlackConnections: (() -> Void)? = nil
    var optimisticQueued: Bool = false
    var onRetryHandoff: (() -> Void)? = nil
    var onAskForProposal: ((String) -> Void)? = nil
    var twoColumnEnabled: Bool = false
    var sideRailWidth: CGFloat = 345
    @ViewBuilder var sideRailTop: () -> SideRailTop
    @ViewBuilder var sideRailBottom: () -> SideRailBottom

    @State private var showCcRow = false
    @State private var showBccRow = false
    @State private var pendingToInput = ""
    @State private var pendingCcInput = ""
    @State private var pendingBccInput = ""
    @State private var contextExpanded = false
    @State private var editingSlackChannel = false
    @State private var editingPlainAction = false
    @State private var plainEditDraft = ""
    @State private var plainFocusNonce = 0
    @State private var highlightedStepIndex: Int? = nil
    @State private var skippedProposalIDs: Set<String> = []

    private var busy: Bool {
        isSavingEdits || isSubmittingDecision || directSend.preparing || directSend.sending
    }

    private var hasEditableEmailDraft: Bool {
        if case .email = draftAction?.kind { return true }
        return false
    }

    private var currentSlackDirectSendTarget: (draft: V2EditableSlackDraft, workspace: V2SlackWorkspaceRecord)? {
        guard case let .slack(slack) = draftAction?.kind,
              slackReceipt == nil,
              !slack.clipboardText.isEmpty,
              V2DraftParser.detectPlaceholders(in: slack.body).isEmpty else {
            return nil
        }
        let resolved = V2SlackAccounts.shared.resolveWorkspace(for: slack)
        guard let ws = resolved.connected, V2SlackAccounts.shared.isUsable(ws) else { return nil }
        return (slack, ws)
    }

    private var currentEmailPlaceholders: [String] {
        guard case let .email(email) = draftAction?.kind else { return [] }
        return V2DraftParser.detectPlaceholders(in: email.subject + "\n" + email.body)
    }

    private var canDirectSendCurrentEmail: Bool {
        guard case let .email(email) = draftAction?.kind else { return false }
        if !currentEmailPlaceholders.isEmpty { return false }
        var draftForValidation = email
        let extra = V2DraftParser.parseRecipients(pendingToInput)
        if !extra.isEmpty { draftForValidation.to.append(contentsOf: extra) }
        return directSend.canDirectSend(
            item: item,
            draft: draftForValidation,
            gmailAccount: gmailAccount,
            busy: isSavingEdits || isSubmittingDecision
        )
    }

    private func doneGmailURL(for action: V2ParsedProposedAction?) -> URL? {
        if case let .email(email) = action?.kind {
            return V2GmailThreadLink.url(
                threadID: directSend.threadContext?.threadID ?? email.threadID,
                subject: email.subject,
                recipient: email.validToAddresses.first
            )
        }
        if let receipt = directSend.effectiveReceipt(for: item) {
            return V2GmailThreadLink.url(
                threadID: directSend.threadContext?.threadID,
                subject: receipt.subject,
                recipient: receipt.to.first
            )
        }
        return nil
    }

    private var showCoreStepsCard: Bool {
        let coreSteps = classification.coreSteps
        return !coreSteps.isEmpty && (
            coreSteps.count > 1
                || classification.stage == .approvedWorking
                || coreSteps.contains(where: \.hasDependencies)
                || !liveStatus.stepStatuses.isEmpty
                || !liveStatus.cardStatuses.isEmpty
                || highlightedStepIndex != nil
        )
    }

    private var hasNonBoilerplateSummary: Bool {
        guard let action = draftAction else { return false }
        return !action.actionSummary.isEmpty
            && !V2StructuredPlanParser.isBoilerplateActionSummary(action.actionSummary)
    }

    /// True when the left column would otherwise only hold a thin 1-row action bar (e.g. Archive / Mark done card),
    /// so keeping the Recommended Action headline on the left keeps both columns visually balanced.
    private var keepSummaryInPrimaryColumn: Bool {
        guard hasNonBoilerplateSummary, let action = draftAction else { return false }
        guard case let .plain(text) = action.kind else { return false }
        if showCoreStepsCard { return false }
        let structured = V2StructuredPlanParser.parse(
            rawText: text,
            stripAgentTake: !action.agentTake.isEmpty,
            stripActionSummary: true
        )
        return structured.isEmpty
    }

    /// Always use the consistent two-column layout across ALL tasks when the modal has room.
    private var useSplitTwoColumn: Bool {
        twoColumnEnabled
    }

    var body: some View {
        let keepSummaryLeft = keepSummaryInPrimaryColumn
        Group {
            if useSplitTwoColumn {
                HStack(alignment: .top, spacing: 20) {
                    primaryActionColumn(isSplitLayout: true, keepSummaryLeft: keepSummaryLeft)
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                    contextSideRailColumn(keepSummaryLeft: keepSummaryLeft)
                        .frame(width: sideRailWidth, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    sideRailTop()
                    primaryActionColumn(isSplitLayout: false, keepSummaryLeft: keepSummaryLeft)
                    sideRailBottom()
                }
            }
        }
        .onChange(of: item.id) {
            contextExpanded = false
            pendingToInput = ""
            pendingCcInput = ""
            pendingBccInput = ""
            showCcRow = false
            showBccRow = false
            editingSlackChannel = false
            editingPlainAction = false
            plainEditDraft = ""
            highlightedStepIndex = nil
            skippedProposalIDs = []
        }
        .onChange(of: draftAction?.kind) {
            if case let .email(email) = draftAction?.kind {
                if !email.cc.isEmpty { showCcRow = true }
                if !email.bcc.isEmpty { showBccRow = true }
            }
        }
        .onChange(of: pendingToInput) {
            if !pendingToInput.trimmingCharacters(in: .whitespaces).isEmpty {
                onRecipientEdited()
            }
        }
    }

    @ViewBuilder
    private func primaryActionColumn(isSplitLayout: Bool, keepSummaryLeft: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !isSplitLayout {
                // Single-column fallback keeps Stage Banner at top
                stageBannerView(compact: false)
            }

            // Amber Flags / issues box stays directly above the action so blockers are never missed
            if !classification.flags.isEmpty {
                V2FlagsIssuesBox(flags: classification.flags) { stepIndex in
                    withAnimation(V2Theme.snappy) {
                        highlightedStepIndex = stepIndex
                    }
                }
            }

            if classification.stage == .done {
                V2DoneSummaryCard(
                    item: item,
                    receipt: directSend.effectiveReceipt(for: item),
                    gmailURL: doneGmailURL(for: draftAction),
                    steps: classification.steps,
                    feedbackPill: feedbackPill
                )
            } else if let action = draftAction {
                if !isSplitLayout,
                   V2AgentTakeCard.hasVisibleContent(
                    points: action.agentTake,
                    compact: false,
                    allowInlineCTA: !isPlainKind(action.kind),
                    recommendedCTA: classification.primaryCTA
                   ) {
                    V2AgentTakeCard(
                        points: action.agentTake,
                        compact: false,
                        allowInlineCTA: !isPlainKind(action.kind),
                        recommendedCTA: classification.primaryCTA,
                        busy: busy,
                        hasNotionPage: hasNotionPage,
                        onMarkDone: onMarkDone,
                        onArchive: onArchive,
                        onRevise: onRevise
                    )
                }

                if hasNonBoilerplateSummary && (!isSplitLayout || keepSummaryLeft) {
                    recommendedActionSummaryCard(action.actionSummary, compact: false)
                }

                // In-card agent questions (from Agent question sections or Step N [agent_question] lines)
                let agentQuestions = combinedAgentQuestions()
                if !agentQuestions.isEmpty {
                    let outbox = V2DecisionOutbox.shared
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(agentQuestions) { question in
                            let notionAnswer = liveStatus.answeredQuestions[question.id]?.answer
                            let outboxAnswer = outbox.pendingOrDeliveredAnswer(
                                pageID: notionPageID,
                                taskID: item.id,
                                questionID: question.id
                            )
                            let answered = notionAnswer ?? outboxAnswer ?? optimisticAnswers[question.id]
                            let delivery: V2DecisionOutbox.DeliveryStatus? = {
                                if let state = outbox.deliveryState(pageID: notionPageID, taskID: item.id, questionID: question.id) {
                                    return state
                                }
                                return notionAnswer != nil ? .delivered : nil
                            }()
                            V2AgentQuestionCard(
                                question: question,
                                agentName: originAgent.name,
                                answeredText: answered,
                                deliveryState: delivery,
                                busy: busy
                            ) { q, opt in
                                onSelectAgentQuestionOption?(q, opt)
                            }
                        }
                    }
                }

                // Decision question card (replaces send CTA with answer field)
                if case let .answerDecision(_, _, question) = classification.primaryCTA {
                    V2DecisionAnswerCard(
                        question: question,
                        agentName: originAgent.name,
                        busy: busy,
                        hasNotionPage: hasNotionPage,
                        answerText: $decisionAnswerText,
                        onSendAnswer: onSendDecisionAnswer
                    )
                }

                // In split layout, show message drafts (email/Slack/ambiguous) FIRST at the very top of the left column,
                // while plain multi-step cards show the executable steps right above the Approve action bar.
                let isMessageDraftKind: Bool = {
                    switch action.kind {
                    case .email, .slack, .ambiguous: return true
                    case .plain: return false
                    }
                }()

                if showCoreStepsCard && (!isSplitLayout || !isMessageDraftKind) {
                    typedStepsCardView
                }

                if !isSplitLayout, !classification.proposalSteps.isEmpty {
                    V2ProposalIdeasCard(
                        proposals: classification.proposalSteps,
                        agentName: originAgent.name,
                        busy: busy,
                        liveStatus: liveStatus,
                        compact: false,
                        skippedIDs: $skippedProposalIDs,
                        onApproveProposal: { step in
                            onApproveSingleStep(step)
                        }
                    )
                }

                switch action.kind {
                case let .email(email):
                    if let receipt = directSend.effectiveReceipt(for: item) {
                        V2SentEmailReceiptCard(
                            receipt: receipt,
                            feedbackPill: feedbackPill,
                            gmailURL: doneGmailURL(for: action)
                        )
                    } else {
                        editableEmailCard(email)
                    }
                case let .slack(slack):
                    editableSlackCard(slack)
                case let .ambiguous(ambiguous):
                    ambiguousDraftCard(ambiguous)
                case let .plain(text):
                    editablePlainCard(text, showHeading: action.actionSummary.isEmpty, hasAgentTake: !action.agentTake.isEmpty)
                }

                if showCoreStepsCard && isSplitLayout && isMessageDraftKind {
                    typedStepsCardView
                }

                if !action.nextSteps.isEmpty && classification.steps.count <= 1 && !isPlainKind(action.kind) {
                    V2NextStepsCard(steps: action.nextSteps, compact: false)
                }
            } else {
                emptyProposedActionCard
            }
        }
    }

    @ViewBuilder
    private func contextSideRailColumn(keepSummaryLeft: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. Direct preview CTAs (HTML / Localhost / Work) + colored agent status & signal banners
            sideRailTop()

            // 2. Stage banner (e.g. Preparing drafts and steps, Ready for final look, Waiting on reply)
            if V2StageBanner.hasVisibleContent(stage: classification.stage, holdUntil: classification.holdUntil) {
                stageBannerView(compact: true)
            }

            if classification.stage != .done, let action = draftAction {
                // 3. Recommended action summary (when hero action card is on the left)
                if hasNonBoilerplateSummary && !keepSummaryLeft {
                    recommendedActionSummaryCard(action.actionSummary, compact: true)
                }

                // 4. Why this matters & what the agent recommends / suggests (never render empty boilerplate box)
                let showInlineTakeCTA = !isPlainKind(action.kind)
                if V2AgentTakeCard.hasVisibleContent(
                    points: action.agentTake,
                    compact: true,
                    allowInlineCTA: showInlineTakeCTA,
                    recommendedCTA: classification.primaryCTA
                ) {
                    V2AgentTakeCard(
                        points: action.agentTake,
                        compact: true,
                        allowInlineCTA: showInlineTakeCTA,
                        recommendedCTA: classification.primaryCTA,
                        busy: busy,
                        hasNotionPage: hasNotionPage,
                        onMarkDone: onMarkDone,
                        onArchive: onArchive,
                        onRevise: onRevise
                    )
                }

                // 5. Proactive ideas from agent
                if !classification.proposalSteps.isEmpty {
                    V2ProposalIdeasCard(
                        proposals: classification.proposalSteps,
                        agentName: originAgent.name,
                        busy: busy,
                        liveStatus: liveStatus,
                        compact: true,
                        skippedIDs: $skippedProposalIDs,
                        onApproveProposal: { step in
                            onApproveSingleStep(step)
                        }
                    )
                }
            }

            // 6. Always-present concise task context & source links card so EVERY task has a rich right column
            sideRailBottom()
        }
    }

    private func stageBannerView(compact: Bool) -> some View {
        V2StageBanner(
            stage: classification.stage,
            agentName: originAgent.name,
            holdUntil: classification.holdUntil,
            hasFollowUpDraft: classification.hasFollowUpDraft,
            liveStatus: liveStatus,
            approvedAt: approvedAt,
            steps: classification.steps,
            busy: busy,
            optimisticQueued: optimisticQueued,
            compact: compact,
            onRetryHandoff: onRetryHandoff
        )
    }

    private var typedStepsCardView: some View {
        let slackDirectTarget = currentSlackDirectSendTarget
        return V2TypedStepsCard(
            steps: classification.coreSteps,
            stage: classification.stage,
            agentName: originAgent.name,
            hasEditableEmailDraft: hasEditableEmailDraft,
            canDirectSendEmail: canDirectSendCurrentEmail,
            hasEditableSlackDraft: slackDirectTarget != nil,
            canDirectSendSlack: slackDirectTarget != nil,
            busy: busy,
            liveStatus: liveStatus,
            approvedAt: approvedAt,
            highlightedStepIndex: highlightedStepIndex,
            onApproveStep: { step in
                onApproveSingleStep(step)
            },
            onDirectSendEmailStep: {
                commitPendingRecipients()
                onDirectSendEmail()
            },
            onDirectSendSlackStep: {
                if let target = currentSlackDirectSendTarget {
                    onRequestDirectSlackSend?(target.draft, target.workspace)
                }
            },
            onMarkDoneStep: {
                onMarkDone()
            },
            onArchiveStep: {
                onArchive?()
            }
        )
    }

    private func recommendedActionSummaryCard(_ summary: String, compact: Bool) -> some View {
        let parsed = V2TextHelpers.links(in: summary)
        let displaySummary = V2PlainText.humanizePreservingMarkdown(parsed.text, agentName: originAgent.name)
        let isTimingNote = V2DraftParser.isFollowUpTimingNote(summary)
        return VStack(alignment: .leading, spacing: 6) {
            if isTimingNote {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V2Theme.statusColor(.waiting))
                    labelHeader("FOLLOW-UP TIMING")
                }
            } else {
                labelHeader("RECOMMENDED ACTION")
            }
            if !displaySummary.isEmpty {
                Text(V2RichMarkdownParser.inlineAttributed(displaySummary, agentName: originAgent.name))
                    .font(.system(size: isTimingNote ? (compact ? 12.5 : 13.5) : (compact ? 13.5 : 15), weight: isTimingNote ? .medium : .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !parsed.urls.isEmpty {
                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(parsed.urls, id: \.self) { url in
                        V2LinkPill(url: url)
                    }
                }
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isTimingNote ? V2Theme.statusColor(.waiting).opacity(0.08) : V2Theme.surface,
            in: V2Theme.cardShape
        )
        .overlay(
            V2Theme.cardShape.strokeBorder(
                isTimingNote ? V2Theme.statusColor(.waiting).opacity(0.30) : V2Theme.border,
                lineWidth: 1
            )
        )
    }

    // MARK: - Ambiguous Channel Draft Card

    private func ambiguousDraftCard(_ ambiguous: V2AmbiguousDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            V2AmbiguousChannelBanner(
                onTreatAsSlack: { onChooseChannel(.slack) },
                onTreatAsEmail: { onChooseChannel(.email) }
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("❓ Message draft (pick Slack or email)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer()
                    V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ambiguous.body, forType: .string)
                        onCopied("Draft copied")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Rectangle().fill(V2Theme.border).frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    if !ambiguous.recipientHint.isEmpty {
                        HStack(spacing: 8) {
                            Text("To")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textTertiary)
                                .frame(width: 52, alignment: .leading)
                            Text(ambiguous.recipientHint)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                    }
                    if !ambiguous.subjectHint.isEmpty {
                        HStack(spacing: 8) {
                            Text("Subject")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textTertiary)
                                .frame(width: 52, alignment: .leading)
                            Text(ambiguous.subjectHint)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                    }
                    Text(ambiguous.body)
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                .padding(16)

                Rectangle().fill(V2Theme.border).frame(height: 1)

                HStack(spacing: 8) {
                    V2SecondaryButton(
                        title: "Ask for changes",
                        systemImage: "arrow.uturn.left",
                        disabled: busy || !hasNotionPage
                    ) {
                        onRevise()
                    }
                    V2DestructiveGhostButton(title: "Discard", disabled: busy) {
                        onDiscard()
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(V2Theme.surface)
            }
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
        }
    }

    // MARK: - Email Draft Card (TaskBoard Brain Style + Direct Gmail Send)

    private func editableEmailCard(_ email: V2EditableEmailDraft) -> some View {
        let fromBinding = Binding<String>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.fromAddress }
                return email.fromAddress
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.from = newValue
                current.kind = .email(d)
                draftAction = current
            }
        )
        let toBinding = Binding<[String]>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.to }
                return email.to
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.to = newValue
                current.kind = .email(d)
                draftAction = current
                onRecipientEdited()
            }
        )
        let ccBinding = Binding<[String]>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.cc }
                return email.cc
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.cc = newValue
                current.kind = .email(d)
                draftAction = current
            }
        )
        let bccBinding = Binding<[String]>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.bcc }
                return email.bcc
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.bcc = newValue
                current.kind = .email(d)
                draftAction = current
            }
        )
        let subjectBinding = Binding<String>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.subject }
                return email.subject
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.subject = newValue
                current.kind = .email(d)
                draftAction = current
            }
        )
        let bodyBinding = Binding<String>(
            get: {
                if case let .email(d) = draftAction?.kind { return d.body }
                return email.body
            },
            set: { newValue in
                guard var current = draftAction, case var .email(d) = current.kind else { return }
                d.body = newValue
                current.kind = .email(d)
                draftAction = current
            }
        )

        let pendingParsedTo = V2DraftParser.parseRecipients(pendingToInput)
        var draftForValidation = email
        if !pendingParsedTo.isEmpty {
            draftForValidation.to.append(contentsOf: pendingParsedTo)
        }
        let hasValidTo = !draftForValidation.validToAddresses.isEmpty
        let effectiveContext = directSend.threadContext ?? V2ThreadContextSummary.fromDraft(email)

        let canDirectSend = directSend.canDirectSend(
            item: item,
            draft: draftForValidation,
            gmailAccount: gmailAccount,
            busy: isSavingEdits || isSubmittingDecision
        )
        let disabledHint = directSend.disabledHint(
            item: item,
            draft: draftForValidation,
            gmailAccount: gmailAccount
        )
        let selectedAlias = directSend.selectedAlias(for: email)
        let editorLocked = busy || (directSend.loadingGmail && item.gmailDraftLink != nil)
        let showingMissingRecipientWarning = !directSend.resolvingRecipients
            && !hasValidTo
            && pendingToInput.trimmingCharacters(in: .whitespaces).isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            // Card header
            HStack(spacing: 8) {
                V2SourceIconView(.gmail, size: 15)
                Text("✉️ Email draft")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)

                if isDirty {
                    V2Chip(
                        text: "Unsaved changes",
                        color: V2Theme.revisionOrange,
                        background: V2Theme.revisionOrange.opacity(0.13),
                        border: V2Theme.revisionOrange.opacity(0.28)
                    )
                }

                Spacer()

                if gmailAccount != nil || OutlookSender.shared.isConnected {
                    V2GhostButton(title: "Mail", systemImage: "gearshape", compact: true, disabled: busy) {
                        onOpenGmailSettings()
                    }
                    .help("Manage your Gmail and Outlook sender accounts")
                }

                V2GhostButton(title: "Slack", systemImage: "bubble.left", compact: true, disabled: busy) {
                    onChooseChannel(.slack)
                }
                .help("Switch this draft to Slack instead of email")

                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    commitPendingRecipients()
                    if case let .email(latest) = draftAction?.kind {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(latest.clipboardText, forType: .string)
                        onCopied("✉️ Email draft copied")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Collapsible "Following up on" context box above the email header fields
            if let effectiveContext {
                V2FollowingUpContextBox(
                    context: effectiveContext,
                    isExpanded: $contextExpanded
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)
            }

            // From / To / Cc / Bcc / Subject fields
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    Text("From")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 52, alignment: .leading)

                    if !directSend.aliases.isEmpty {
                        let outlookAddr = OutlookSender.shared.account
                        let selectedIsOutlook = selectedAlias.map { sel in
                            outlookAddr?.caseInsensitiveCompare(sel) == .orderedSame
                        } ?? false
                        Menu {
                            ForEach(directSend.aliases, id: \.self) { alias in
                                let isOutlook = outlookAddr?.caseInsensitiveCompare(alias) == .orderedSame
                                let labelText = isOutlook ? "\(alias) (Outlook)" : alias
                                Button {
                                    fromBinding.wrappedValue = alias
                                } label: {
                                    if alias.caseInsensitiveCompare(fromBinding.wrappedValue) == .orderedSame {
                                        Label(labelText, systemImage: "checkmark")
                                    } else {
                                        Text(labelText)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(selectedAlias ?? "Pick a sender address")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(selectedAlias == nil ? V2Theme.revisionOrange : V2Theme.textPrimary)
                                if selectedIsOutlook {
                                    Text("Outlook")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(V2Theme.focusBlue)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(V2Theme.focusBlue.opacity(0.12), in: Capsule())
                                }
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(V2Theme.surfaceRaised, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(editorLocked)
                    } else {
                        Text(fromBinding.wrappedValue)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                    }

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)

                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1).padding(.leading, 16)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        Text("To")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 52, alignment: .leading)
                            .padding(.top, 5)

                        V2RecipientChipRow(
                            recipients: toBinding,
                            pendingInput: $pendingToInput,
                            placeholder: email.to.isEmpty ? "Add email address…" : "+ Add",
                            isEnabled: !editorLocked
                        )

                        HStack(spacing: 4) {
                            if !showCcRow && email.cc.isEmpty {
                                Button {
                                    withAnimation(V2Theme.snappy) { showCcRow = true }
                                } label: {
                                    Text("Cc")
                                        .font(V2Theme.micro)
                                        .foregroundStyle(V2Theme.textTertiary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(V2Theme.surfaceRaised.opacity(0.65), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            if !showBccRow && email.bcc.isEmpty {
                                Button {
                                    withAnimation(V2Theme.snappy) { showBccRow = true }
                                } label: {
                                    Text("Bcc")
                                        .font(V2Theme.micro)
                                        .foregroundStyle(V2Theme.textTertiary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(V2Theme.surfaceRaised.opacity(0.65), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    }

                    if directSend.resolvingRecipients && !hasValidTo {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Finding email address…")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        .padding(.leading, 62)
                    } else if showingMissingRecipientWarning {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(V2DirectSendController.missingRecipientMessage)
                                .font(V2Theme.micro)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(V2Theme.revisionOrange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.28), lineWidth: 1))
                        .padding(.leading, 62)
                    } else if let source = directSend.autoFilledSource, !email.validToAddresses.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(source.caption)
                                .font(V2Theme.micro)
                        }
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.leading, 62)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)

                if showCcRow || !email.cc.isEmpty {
                    Rectangle().fill(V2Theme.borderSubtle).frame(height: 1).padding(.leading, 16)

                    HStack(alignment: .top, spacing: 10) {
                        Text("Cc")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 52, alignment: .leading)
                            .padding(.top, 5)

                        V2RecipientChipRow(
                            recipients: ccBinding,
                            pendingInput: $pendingCcInput,
                            placeholder: "Add Cc...",
                            isEnabled: !editorLocked
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }

                if showBccRow || !email.bcc.isEmpty {
                    Rectangle().fill(V2Theme.borderSubtle).frame(height: 1).padding(.leading, 16)

                    HStack(alignment: .top, spacing: 10) {
                        Text("Bcc")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 52, alignment: .leading)
                            .padding(.top, 5)

                        V2RecipientChipRow(
                            recipients: bccBinding,
                            pendingInput: $pendingBccInput,
                            placeholder: "Add Bcc...",
                            isEnabled: !editorLocked
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }

                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1).padding(.leading, 16)

                HStack(alignment: .center, spacing: 10) {
                    Text("Subject")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 52, alignment: .leading)

                    TextField("Subject", text: subjectBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .disabled(editorLocked)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            if email.hadInlineNotes || ((effectiveContext?.threadID ?? email.threadID) == nil && !directSend.resolvingRecipients) {
                HStack(spacing: 8) {
                    if email.hadInlineNotes {
                        V2Chip(
                            text: "⚠️ Agent notes moved below",
                            color: V2Theme.revisionOrange,
                            background: V2Theme.revisionOrange.opacity(0.12),
                            border: V2Theme.revisionOrange.opacity(0.28)
                        )
                    }
                    if (effectiveContext?.threadID ?? email.threadID) == nil && !directSend.resolvingRecipients {
                        Text("Will send as a new email")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            // Interactive 2-column fill-in table + live draft update + Regenerate CTA when placeholders exist
            V2PlaceholderFillerCard(
                itemID: item.id,
                taskSnapshot: modalTaskSnapshot,
                isSlack: false,
                subject: subjectBinding,
                bodyText: bodyBinding,
                compact: false,
                isDisabled: editorLocked,
                onRegenerated: { toast in
                    onCopied(toast)
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)

            // Roomy growing body editor (min 220 pt tall)
            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 220,
                isEnabled: !editorLocked,
                focusNonce: 0
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if !email.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                Rectangle().fill(V2Theme.border).frame(height: 1)
                V2AgentNotesDisclosure(
                    notes: email.agentNotes,
                    informationalFlags: classification.informationalFlags
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Footer action buttons for email:
            // Primary Send (opens confirmation sheet), Secondary Hand back to agent, Revise, Discard, Save edits
            emailActionBar(
                canDirectSend: canDirectSend,
                disabledHint: disabledHint,
                suppressMissingRecipientHint: showingMissingRecipientWarning,
                showSaveEdits: isDirty && hasNotionPage,
                threadURL: V2GmailThreadLink.url(
                    threadID: effectiveContext?.threadID ?? email.threadID,
                    subject: email.subject,
                    recipient: draftForValidation.validToAddresses.first
                )
            )
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.cardShadow, radius: 10, y: 3)
    }

    // MARK: - Slack Draft Card

    private func editableSlackCard(_ slack: V2EditableSlackDraft) -> some View {
        let channelBinding = Binding<String>(
            get: {
                if case let .slack(d) = draftAction?.kind { return d.channel }
                return slack.channel
            },
            set: { newValue in
                guard var current = draftAction, case var .slack(d) = current.kind else { return }
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed != d.channel.trimmingCharacters(in: .whitespacesAndNewlines) {
                    d.channelID = nil
                    d.channelName = nil
                    d.recipientName = nil
                    d.threadTS = nil
                    d.slackLink = nil
                    d.threadNote = nil
                }
                d.channel = newValue
                current.kind = .slack(d)
                draftAction = current
            }
        )
        let bodyBinding = Binding<String>(
            get: {
                if case let .slack(d) = draftAction?.kind { return d.body }
                return slack.body
            },
            set: { newValue in
                guard var current = draftAction, case var .slack(d) = current.kind else { return }
                d.body = newValue
                current.kind = .slack(d)
                draftAction = current
            }
        )

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                V2SourceIconView(.slack, size: 15)
                Text("💬 Slack draft")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)

                if !slack.displayHeader.isEmpty {
                    Text(slack.displayHeader)
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if isDirty {
                    V2Chip(
                        text: "Unsaved changes",
                        color: V2Theme.revisionOrange,
                        background: V2Theme.revisionOrange.opacity(0.13),
                        border: V2Theme.revisionOrange.opacity(0.28)
                    )
                }

                if slack.hadInlineNotes {
                    V2Chip(
                        text: "⚠️ Agent notes moved below",
                        color: V2Theme.revisionOrange,
                        background: V2Theme.revisionOrange.opacity(0.12),
                        border: V2Theme.revisionOrange.opacity(0.28)
                    )
                }

                Spacer()

                V2GhostButton(title: "Email", systemImage: "envelope", compact: true, disabled: busy) {
                    onChooseChannel(.email)
                }
                .help("Switch this draft to Email (Gmail) instead of Slack")

                V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                    if case let .slack(latest) = draftAction?.kind {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(latest.clipboardText, forType: .string)
                        onCopied("💬 Slack draft copied")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Channel / person / thread context chip row
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Channel")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: 56, alignment: .leading)

                    if editingSlackChannel {
                        TextField("#channel or @person", text: channelBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                            .onSubmit { editingSlackChannel = false }
                        V2GhostButton(title: "Done", compact: true) {
                            editingSlackChannel = false
                        }
                    } else {
                        let chipLabel = slack.displayHeader.isEmpty
                            ? (slack.channel.isEmpty ? "Pick a channel or person" : slack.channel)
                            : slack.displayHeader
                        Button {
                            editingSlackChannel = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: chipLabel.hasPrefix("#") ? "number" : "person.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(chipLabel)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: "pencil")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                            .foregroundStyle(chipLabel == "Pick a channel or person" ? V2Theme.textTertiary : V2Theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(V2Theme.surfaceRaised, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Click to change where this goes")

                        if !slack.workspace.isEmpty {
                            V2Chip(
                                text: slack.workspace,
                                color: V2Theme.textSecondary,
                                background: V2Theme.chipSurface,
                                border: V2Theme.border
                            )
                        }
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Interactive 2-column fill-in table + live Slack update + Regenerate CTA when placeholders exist
            V2PlaceholderFillerCard(
                itemID: item.id,
                taskSnapshot: modalTaskSnapshot,
                isSlack: true,
                subject: .constant(""),
                bodyText: bodyBinding,
                compact: false,
                isDisabled: busy,
                onRegenerated: { toast in
                    onCopied(toast)
                }
            )
            .padding(.horizontal, 16)
            .padding(.top, 12)

            // Roomy growing body editor (min 220 pt tall)
            V2GrowingTextEditor(
                text: bodyBinding,
                minHeight: 220,
                isEnabled: !busy,
                focusNonce: 0
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Text("Draft lives here in TaskBoard (Slack doesn't support unsent API drafts). Click Send to post straight to Slack, or Copy & open in Slack.")
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textTertiary)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            if !slack.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                Rectangle().fill(V2Theme.border).frame(height: 1)
                V2AgentNotesDisclosure(
                    notes: slack.agentNotes,
                    informationalFlags: classification.informationalFlags
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            slackActionBar(
                slack: slack,
                showSaveEdits: isDirty && hasNotionPage,
                onSave: onSaveEdits
            )
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.cardShadow, radius: 10, y: 3)
    }

    private func isPlainKind(_ kind: V2DraftKind) -> Bool {
        if case .plain = kind { return true }
        return false
    }

    // MARK: - Inline-Editable Non-Draft Proposed Action (Structured Steps + Extracted Outbound Draft)

    private func editablePlainCard(_ text: String, showHeading: Bool, hasAgentTake: Bool = false) -> some View {
        let structured = V2StructuredPlanParser.parse(
            rawText: text,
            stripAgentTake: hasAgentTake,
            stripActionSummary: !showHeading
        )

        return VStack(alignment: .leading, spacing: 14) {
            if editingPlainAction {
                VStack(alignment: .leading, spacing: 0) {
                    V2GrowingTextEditor(
                        text: $plainEditDraft,
                        minHeight: 160,
                        isEnabled: !busy,
                        focusNonce: plainFocusNonce
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    Rectangle().fill(V2Theme.border).frame(height: 1)

                    HStack(spacing: 8) {
                        V2PrimaryButton(
                            title: isSavingEdits ? "Saving…" : "Save",
                            systemImage: "checkmark",
                            disabled: busy || plainEditDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            if var current = draftAction {
                                current.kind = .plain(plainEditDraft)
                                draftAction = current
                            }
                            editingPlainAction = false
                            onSaveEdits()
                        }

                        V2GhostButton(title: "Cancel", disabled: busy) {
                            editingPlainAction = false
                            plainEditDraft = text
                        }

                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(V2Theme.surface, in: V2Theme.cardShape)
                .overlay(V2Theme.cardShape.strokeBorder(V2Theme.focusBlue.opacity(0.65), lineWidth: 1.25))
            } else {
                // 3. WHAT NEEDS TO HAPPEN (clean deduplicated numbered steps, rich Markdown + tables, links, open questions)
                let coreStepsShownAbove = !classification.coreSteps.isEmpty
                    && (classification.coreSteps.count > 1 || classification.stage == .approvedWorking || classification.coreSteps.contains(where: \.hasDependencies) || !liveStatus.stepStatuses.isEmpty || !liveStatus.cardStatuses.isEmpty || highlightedStepIndex != nil)
                let visibleSteps: [String] = coreStepsShownAbove ? [] : structured.steps
                let hasPlanContent = !visibleSteps.isEmpty
                    || !structured.proseBlocks.isEmpty
                    || !structured.draftMarkdown.isEmpty
                    || !structured.links.isEmpty
                    || !structured.openQuestions.isEmpty

                if hasPlanContent {
                    VStack(alignment: .leading, spacing: 14) {
                        if !visibleSteps.isEmpty || !structured.proseBlocks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    labelHeader(visibleSteps.isEmpty ? "PLAN" : "WHAT WE'LL DO")
                                    Spacer()
                                    if hasNotionPage {
                                        V2GhostButton(title: "Edit", systemImage: "pencil", compact: true, disabled: busy) {
                                            beginPlainEdit(text)
                                        }
                                    }
                                }

                                VStack(alignment: .leading, spacing: 0) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        ForEach(Array(visibleSteps.enumerated()), id: \.offset) { idx, stepText in
                                            let parsedStep = V2TextHelpers.links(in: stepText)
                                            HStack(alignment: .top, spacing: 11) {
                                                Text("\(idx + 1)")
                                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                                                    .foregroundStyle(V2Theme.focusBlue)
                                                    .frame(width: 22, height: 22)
                                                    .background(V2Theme.surfaceRaised, in: Circle())

                                                VStack(alignment: .leading, spacing: 6) {
                                                    Text(V2RichMarkdownParser.inlineAttributed(
                                                        parsedStep.text,
                                                        agentName: originAgent.name,
                                                        autoBoldLeadIn: true
                                                    ))
                                                    .font(V2Theme.bodyRegular)
                                                    .foregroundStyle(V2Theme.textPrimary)
                                                    .lineSpacing(4.5)
                                                    .textSelection(.enabled)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                    if !parsedStep.urls.isEmpty {
                                                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                                            ForEach(parsedStep.urls, id: \.self) { url in
                                                                V2LinkPill(url: url)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            if idx < visibleSteps.count - 1 {
                                                Rectangle()
                                                    .fill(V2Theme.border.opacity(0.6))
                                                    .frame(height: 1)
                                                    .padding(.leading, 33)
                                            }
                                        }

                                        ForEach(Array(structured.proseBlocks.enumerated()), id: \.offset) { _, block in
                                            V2RichMarkdownView(
                                                rawMarkdown: block,
                                                agentName: originAgent.name,
                                                compact: false
                                            )
                                        }
                                    }
                                    .padding(16)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if structured.embeddedDraft == nil && structured.draftMarkdown.isEmpty {
                                        if !structured.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                                            Rectangle().fill(V2Theme.border).frame(height: 1)
                                            V2AgentNotesDisclosure(
                                                notes: structured.agentNotes,
                                                informationalFlags: classification.informationalFlags
                                            )
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 10)
                                        }

                                        Rectangle().fill(V2Theme.border).frame(height: 1)

                                        plainActionBar(
                                            showSaveEdits: isDirty && hasNotionPage,
                                            onSave: onSaveEdits
                                        )
                                    }
                                }
                                .background(V2Theme.surface, in: V2Theme.cardShape)
                                .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                        }

                        // Dedicated rich-Markdown Draft / Brief card (with real visual tables, bold, bullets, headings)
                        if !structured.draftMarkdown.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    labelHeader("DRAFT")
                                    Spacer()
                                    if visibleSteps.isEmpty && structured.proseBlocks.isEmpty && hasNotionPage {
                                        V2GhostButton(title: "Edit", systemImage: "pencil", compact: true, disabled: busy) {
                                            beginPlainEdit(text)
                                        }
                                    }
                                    V2GhostButton(title: "Copy draft", systemImage: "doc.on.doc", compact: true) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(structured.draftMarkdown, forType: .string)
                                        onCopied("Draft copied")
                                    }
                                }

                                VStack(alignment: .leading, spacing: 0) {
                                    V2RichMarkdownView(
                                        rawMarkdown: structured.draftMarkdown,
                                        agentName: originAgent.name,
                                        compact: false
                                    )
                                    .padding(18)

                                    if structured.embeddedDraft == nil {
                                        if !structured.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                                            Rectangle().fill(V2Theme.border).frame(height: 1)
                                            V2AgentNotesDisclosure(
                                                notes: structured.agentNotes,
                                                informationalFlags: classification.informationalFlags
                                            )
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 10)
                                        }

                                        Rectangle().fill(V2Theme.border).frame(height: 1)

                                        plainActionBar(
                                            showSaveEdits: isDirty && hasNotionPage,
                                            onSave: onSaveEdits
                                        )
                                    }
                                }
                                .background(V2Theme.surface, in: V2Theme.cardShape)
                                .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                        }

                        if !structured.links.isEmpty {
                            V2StructuredLinksSection(links: structured.links)
                        }

                        if !structured.openQuestions.isEmpty {
                            V2OpenQuestionsSection(questions: structured.openQuestions, agentName: originAgent.name)
                        }

                        // Action bar fallback when steps were shown in V2TypedStepsCard above and there's no Draft/embeddedDraft
                        if visibleSteps.isEmpty && structured.proseBlocks.isEmpty && structured.draftMarkdown.isEmpty && structured.embeddedDraft == nil {
                            VStack(alignment: .leading, spacing: 0) {
                                plainActionBar(
                                    showSaveEdits: isDirty && hasNotionPage,
                                    onSave: onSaveEdits
                                )
                            }
                            .background(V2Theme.surface, in: V2Theme.cardShape)
                            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }

                // 4. WHAT WE'LL SEND OUT (distinct message card when a plan embeds an outbound email/Slack reply)
                if let embedded = structured.embeddedDraft {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            labelHeader(embedded.channel == .slack ? "MESSAGE TO SEND IN SLACK" : "MESSAGE TO SEND BY EMAIL")
                            Spacer()
                            if embedded.channel == .slack {
                                V2GhostButton(title: "Copy & open in Slack", systemImage: "bubble.left.and.bubble.right", compact: true) {
                                    let tempDraft = V2EditableSlackDraft(
                                        workspace: "",
                                        channel: embedded.slackChannel ?? "",
                                        body: embedded.body
                                    )
                                    V2SlackOpenHelper.copyAndOpen(draft: tempDraft, item: item, onToast: onCopied)
                                }
                            }
                            V2GhostButton(title: "Copy message", systemImage: "doc.on.doc", compact: true) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(embedded.clipboardText, forType: .string)
                                onCopied(embedded.channel == .slack ? "💬 Message copied" : "✉️ Email text copied")
                            }
                        }

                        VStack(alignment: .leading, spacing: 0) {
                            // Recipient / Subject / Channel header strip
                            if embedded.toLine != nil || embedded.ccLine != nil || embedded.subjectLine != nil || embedded.slackChannel != nil {
                                VStack(alignment: .leading, spacing: 5) {
                                    if let ch = embedded.slackChannel, !ch.isEmpty {
                                        embeddedMetaRow(label: "Channel", value: ch)
                                    }
                                    if let to = embedded.toLine, !to.isEmpty {
                                        embeddedMetaRow(label: "To", value: to)
                                    }
                                    if let cc = embedded.ccLine, !cc.isEmpty {
                                        embeddedMetaRow(label: "Cc", value: cc)
                                    }
                                    if let subj = embedded.subjectLine, !subj.isEmpty {
                                        embeddedMetaRow(label: "Subject", value: subj)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(V2Theme.surface)

                                Rectangle().fill(V2Theme.border).frame(height: 1)
                            }

                            Text(embedded.body)
                                .font(V2Theme.bodyRegular)
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(16)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if !structured.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                                Rectangle().fill(V2Theme.border).frame(height: 1)
                                V2AgentNotesDisclosure(
                                    notes: structured.agentNotes,
                                    informationalFlags: classification.informationalFlags
                                )
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            }

                            Rectangle().fill(V2Theme.border).frame(height: 1)

                            plainActionBar(
                                showSaveEdits: isDirty && hasNotionPage,
                                onSave: onSaveEdits
                            )
                        }
                        .background(V2Theme.surface, in: V2Theme.cardShape)
                        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                        .shadow(color: V2Theme.cardShadow, radius: 8, y: 2)
                    }
                } else if structured.isEmpty || !hasPlanContent {
                    // Pure action-only card (e.g. Mark Done / Archive, or steps already rendered in V2TypedStepsCard above)
                    VStack(alignment: .leading, spacing: 0) {
                        if !structured.agentNotes.isEmpty || !classification.informationalFlags.isEmpty {
                            V2AgentNotesDisclosure(
                                notes: structured.agentNotes,
                                informationalFlags: classification.informationalFlags
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            Rectangle().fill(V2Theme.border).frame(height: 1)
                        }
                        plainActionBar(
                            showSaveEdits: isDirty && hasNotionPage,
                            onSave: onSaveEdits
                        )
                    }
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }
        }
    }

    private func embeddedMetaRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .textSelection(.enabled)
        }
    }

    private var emptyProposedActionCard: some View {
        let friendlyAgent = V2PlainText.friendlyAgentName(originAgent.name)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                labelHeader("SUGGESTED ACTION")
                Spacer()
                if hasNotionPage && !editingPlainAction {
                    V2GhostButton(title: "Write a note", systemImage: "plus", compact: true, disabled: busy) {
                        plainEditDraft = ""
                        editingPlainAction = true
                        plainFocusNonce += 1
                    }
                }
            }

            if editingPlainAction {
                VStack(alignment: .leading, spacing: 0) {
                    V2GrowingTextEditor(
                        text: $plainEditDraft,
                        minHeight: 120,
                        isEnabled: !busy,
                        focusNonce: plainFocusNonce
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    Rectangle().fill(V2Theme.border).frame(height: 1)

                    HStack(spacing: 8) {
                        V2PrimaryButton(
                            title: isSavingEdits ? "Saving…" : "Save",
                            systemImage: "checkmark",
                            disabled: busy || plainEditDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            draftAction = V2ParsedProposedAction(
                                kind: .plain(plainEditDraft),
                                actionSummary: "",
                                agentTake: [],
                                nextSteps: []
                            )
                            editingPlainAction = false
                            onSaveEdits()
                        }
                        V2GhostButton(title: "Cancel", disabled: busy) {
                            editingPlainAction = false
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(V2Theme.surface, in: V2Theme.cardShape)
                .overlay(V2Theme.cardShape.strokeBorder(V2Theme.focusBlue.opacity(0.65), lineWidth: 1.25))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No suggested action yet.")
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textTertiary)
                    HStack(spacing: 8) {
                        if case let .askForProposal(title, icon, reviseText) = classification.primaryCTA {
                            V2PrimaryButton(
                                title: isSubmittingDecision ? "Sending…" : title,
                                systemImage: icon,
                                disabled: busy || !hasNotionPage
                            ) {
                                onAskForProposal?(reviseText)
                            }
                            .help("Ask \(friendlyAgent) to suggest clear next steps")
                        }
                        V2SecondaryButton(title: "Ask for changes", systemImage: "arrow.uturn.left", disabled: busy || !hasNotionPage) {
                            onRevise()
                        }
                        V2DestructiveGhostButton(title: "Discard", disabled: busy) {
                            onDiscard()
                        }
                        Spacer()
                    }
                    if let feedbackPill {
                        V2DecisionFeedbackPill(state: feedbackPill)
                    }
                }
            }
        }
    }

    // MARK: - Honest Action Bars (Typed CTAs, never a bare "Send")

    private var modalTaskSnapshot: V2TaskChatSnapshot {
        V2TaskChatSnapshot(
            title: item.title,
            status: V2Theme.statusShortLabel(item.status),
            origin: item.displayOrigin.label,
            kind: item.kind.label,
            client: item.client,
            person: nil,
            due: V2TextHelpers.dueDisplay(item)?.label,
            sourceURL: item.urlString,
            notes: item.notes,
            proposedAction: item.proposedAction,
            notionThreadSummary: nil
        )
    }

    private func placeholderWarningBanner(_ placeholders: [String]) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "list.bullet.rectangle.portrait")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(V2Theme.revisionOrange)
            Text("Fill in \(placeholders.count) remaining \(placeholders.count == 1 ? "detail" : "details") in the table above to unlock Send")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
    }

    private func emailActionBar(
        canDirectSend: Bool,
        disabledHint: String?,
        suppressMissingRecipientHint: Bool,
        showSaveEdits: Bool,
        threadURL: URL?
    ) -> some View {
        let friendlyAgent = V2PlainText.friendlyAgentName(originAgent.name)
        let placeholders = currentEmailPlaceholders
        let effectiveCanDirectSend = canDirectSend && placeholders.isEmpty
        let effectiveDisabledHint = placeholders.first.map { "Fill in \($0) before sending" } ?? disabledHint
        let directSendTitle: String = {
            if case let .sendEmail(title, _) = classification.primaryCTA {
                return title
            }
            if case let .email(email) = draftAction?.kind {
                let first = V2ActionClassifier.recipientFirstName(from: email.to, fallbackPerson: nil)
                if !first.isEmpty { return "Send email to \(first)" }
            }
            return "Send email"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            if !placeholders.isEmpty {
                placeholderWarningBanner(placeholders)
            }
            V2FlowLayout(spacing: 8, lineSpacing: 8) {
                switch classification.primaryCTA {
                case let .sendEmail(title, icon):
                    HStack {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Getting ready…" : title,
                            systemImage: icon,
                            disabled: !effectiveCanDirectSend
                        ) {
                            commitPendingRecipients()
                            onDirectSendEmail()
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")

                case let .approveAllSteps(title, icon, _):
                    // Always let Alex send the email directly from Gmail right here, alongside multi-step approval
                    HStack {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Getting ready…" : directSendTitle,
                            systemImage: "envelope.fill",
                            disabled: !effectiveCanDirectSend
                        ) {
                            commitPendingRecipients()
                            onDirectSendEmail()
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")

                    V2SecondaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        commitPendingRecipients()
                        onRequestMultiStepConfirm(classification.steps)
                    }
                    .help("Review all \(classification.steps.count) steps before \(friendlyAgent) starts")

                case let .approveStripe(title, icon, step):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        commitPendingRecipients()
                        onRequestStripeConfirm(step)
                    }
                    .help("Review the Stripe details before \(friendlyAgent) makes the update")

                    V2SecondaryButton(
                        title: directSend.preparing ? "Getting ready…" : directSendTitle,
                        systemImage: "envelope.fill",
                        disabled: !effectiveCanDirectSend
                    ) {
                        commitPendingRecipients()
                        onDirectSendEmail()
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")

                case let .saveDraftOnly(title, icon):
                    HStack {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Getting ready…" : directSendTitle,
                            systemImage: "envelope.fill",
                            disabled: !effectiveCanDirectSend
                        ) {
                            commitPendingRecipients()
                            onDirectSendEmail()
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")

                    V2SecondaryButton(
                        title: isSubmittingDecision ? "Saving…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        commitPendingRecipients()
                        onHandBack()
                    }

                case .none, .answerDecision:
                    HStack {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Getting ready…" : directSendTitle,
                            systemImage: "envelope.fill",
                            disabled: !effectiveCanDirectSend
                        ) {
                            commitPendingRecipients()
                            onDirectSendEmail()
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")

                default:
                    HStack {
                        V2PrimaryButton(
                            title: directSend.preparing ? "Getting ready…" : directSendTitle,
                            systemImage: "envelope.fill",
                            disabled: !effectiveCanDirectSend
                        ) {
                            commitPendingRecipients()
                            onDirectSendEmail()
                        }
                        .keyboardShortcut(.return, modifiers: [.command])
                    }
                    .help(effectiveDisabledHint ?? "Review and send this email directly from Gmail")
                }

                if let threadURL {
                    V2SecondaryButton(
                        title: "Open in Gmail",
                        systemImage: "arrow.up.right.square"
                    ) {
                        NSWorkspace.shared.open(threadURL)
                    }
                    .help("Open the full conversation in Gmail in your browser")
                }

                V2SecondaryButton(
                    title: "Ask for changes",
                    systemImage: "arrow.uturn.left",
                    disabled: busy || !hasNotionPage
                ) {
                    onRevise()
                }
                .help("Ask \(friendlyAgent) to update this draft")

                V2DestructiveGhostButton(
                    title: "Discard",
                    disabled: busy
                ) {
                    onDiscard()
                }
                .help("Discard this task and let \(friendlyAgent) know")

                if showSaveEdits {
                    V2SecondaryButton(
                        title: isSavingEdits ? "Saving…" : "Save changes",
                        systemImage: "checkmark.circle",
                        compact: true,
                        disabled: busy
                    ) {
                        commitPendingRecipients()
                        onSaveEdits()
                    }
                    .help("Save your changes (keeps a copy of the original draft)")
                }
            }

            if gmailAccount == nil && !OutlookSender.shared.isConnected {
                HStack(spacing: 10) {
                    Text("Connect Gmail or Outlook to send straight from TaskBoard.")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                    Spacer(minLength: 0)
                    V2SecondaryButton(
                        title: "Connect email",
                        systemImage: "envelope.badge",
                        compact: true,
                        disabled: busy
                    ) {
                        onOpenGmailSettings()
                    }
                }
            } else if let senderError = directSend.senderError {
                HStack(spacing: 8) {
                    Text(V2PlainText.humanize(senderError))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.dangerRed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    V2GhostButton(title: "Try again", compact: true) {
                        onRetryGmail()
                    }
                    V2GhostButton(title: "Gmail settings", compact: true) {
                        onOpenGmailSettings()
                    }
                }
            } else if directSend.loadingGmail || directSend.preparing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(directSend.preparing ? "Getting email ready…" : "Checking Gmail…")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
            } else if !canDirectSend, let disabledHint,
                      !(suppressMissingRecipientHint && disabledHint == V2DirectSendController.missingRecipientMessage) {
                Text(V2PlainText.humanize(disabledHint))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textTertiary)
            }

            if directSend.confirmation == nil, let prepareError = directSend.prepareError {
                Text(V2PlainText.humanize(prepareError))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let feedbackPill {
                V2DecisionFeedbackPill(state: feedbackPill)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(V2Theme.surface)
    }

    private func combinedAgentQuestions() -> [V2AgentQuestion] {
        var result: [V2AgentQuestion] = liveStatus.questions
        var seenIDs = Set(result.map(\.id))
        for step in classification.steps where step.type == .agentQuestion {
            let qid = step.questionID ?? "q-step-\(step.index)"
            guard !seenIDs.contains(qid) else { continue }
            seenIDs.insert(qid)
            result.append(V2AgentQuestion(
                id: qid,
                question: step.title,
                options: step.questionOptions,
                agentName: originAgent.name,
                timestampLabel: nil,
                stepIndex: step.index
            ))
        }
        return result
    }

    private func slackDestinationLabel(_ slack: V2EditableSlackDraft) -> String {
        if let name = slack.channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let dmName = V2DraftParser.parseDMTarget(from: name) {
                return dmName
            }
            if name.hasPrefix("@") { return name }
            return name.hasPrefix("#") ? name : "#\(name)"
        }
        if let recipient = slack.recipientName?.trimmingCharacters(in: .whitespacesAndNewlines), !recipient.isEmpty {
            return V2DraftParser.parseDMTarget(from: recipient) ?? recipient
        }
        let ch = slack.channel.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dmName = V2DraftParser.parseDMTarget(from: ch) {
            return dmName
        }
        return ch.isEmpty ? "Slack" : ch
    }

    private func slackActionBar(
        slack: V2EditableSlackDraft,
        showSaveEdits: Bool,
        onSave: @escaping () -> Void
    ) -> some View {
        let latestSlack: V2EditableSlackDraft = {
            if case let .slack(current) = draftAction?.kind { return current }
            return slack
        }()
        let resolvedWS = V2SlackAccounts.shared.resolveWorkspace(for: latestSlack)
        let usableWS: V2SlackWorkspaceRecord? = {
            guard let ws = resolvedWS.connected, V2SlackAccounts.shared.isUsable(ws) else { return nil }
            return ws
        }()
        let friendlyAgent = V2PlainText.friendlyAgentName(originAgent.name)
        let destLabel = slackDestinationLabel(latestSlack)
        let slackPlaceholders = V2DraftParser.detectPlaceholders(in: latestSlack.body)
        let slackPlaceholderHint = slackPlaceholders.first.map { "Fill in \($0) before sending" }

        return VStack(alignment: .leading, spacing: 10) {
            if !slackPlaceholders.isEmpty {
                placeholderWarningBanner(slackPlaceholders)
            }
            if let slackReceipt {
                V2SlackReceiptCard(receipt: slackReceipt)
            }

            V2FlowLayout(spacing: 8, lineSpacing: 8) {
                if slackReceipt == nil {
                    if let ws = usableWS {
                        V2PrimaryButton(
                            title: isSubmittingDecision ? "Sending…" : "Send Slack message to \(destLabel)",
                            systemImage: "bubble.left.fill",
                            disabled: busy || latestSlack.clipboardText.isEmpty || !slackPlaceholders.isEmpty
                        ) {
                            onRequestDirectSlackSend?(latestSlack, ws)
                        }
                        .help(slackPlaceholderHint ?? "Send from your account in \(ws.teamName)")
                    } else {
                        Button {
                            onOpenSlackConnections?()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.horizontal.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Connect \(resolvedWS.displayName) Slack")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(V2Theme.revisionOrange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(V2Theme.revisionOrange.opacity(0.42), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Open Connections to link \(resolvedWS.displayName) Slack")
                    }
                }

                V2SecondaryButton(
                    title: "Copy & open in Slack",
                    systemImage: "doc.on.clipboard"
                ) {
                    V2SlackOpenHelper.copyAndOpen(draft: latestSlack, item: item, onToast: onCopied)
                }
                .help("Opens the exact Slack workspace, channel, or DM and copies your message so you can paste and send")

                V2SecondaryButton(
                    title: "Ask for changes",
                    systemImage: "arrow.uturn.left",
                    disabled: busy || !hasNotionPage
                ) {
                    onRevise()
                }
                .help("Ask \(friendlyAgent) to update this draft")

                V2DestructiveGhostButton(
                    title: "Discard",
                    disabled: busy
                ) {
                    onDiscard()
                }
                .help("Discard this task and let \(friendlyAgent) know")

                if showSaveEdits {
                    V2SecondaryButton(
                        title: isSavingEdits ? "Saving…" : "Save changes",
                        systemImage: "checkmark.circle",
                        compact: true,
                        disabled: busy
                    ) {
                        onSave()
                    }
                    .help("Save your changes (keeps a copy of the original draft)")
                }
            }

            let slackDeepLink = latestSlack.resolvedDeepLink(connectedWorkspaces: V2SlackAccounts.shared.workspaces)
            if slackDeepLink.needsWorkspaceSwitch {
                let wsLabel = slackDeepLink.workspaceLabel ?? resolvedWS.displayName
                Text("Open Slack and switch to \(wsLabel)")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let slackSendError, !slackSendError.isEmpty {
                Text(V2PlainText.humanize(slackSendError))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let feedbackPill {
                V2DecisionFeedbackPill(state: feedbackPill)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(V2Theme.surface)
    }

    private func plainActionBar(
        showSaveEdits: Bool,
        onSave: @escaping () -> Void
    ) -> some View {
        let friendlyAgent = V2PlainText.friendlyAgentName(originAgent.name)
        return VStack(alignment: .leading, spacing: 10) {
            V2FlowLayout(spacing: 8, lineSpacing: 8) {
                switch classification.primaryCTA {
                case let .approveStripe(title, icon, step):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onRequestStripeConfirm(step)
                    }
                    .help("Review the Stripe details before \(friendlyAgent) makes the update")

                case let .approveAllSteps(title, icon, _):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onRequestMultiStepConfirm(classification.steps)
                    }
                    .help("Review all \(classification.steps.count) steps before \(friendlyAgent) starts")

                case let .approveAgentPlan(title, icon):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onHandBack()
                    }
                    .help("Approve and let \(friendlyAgent) get started")

                case let .askForProposal(title, icon, reviseText):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy || !hasNotionPage
                    ) {
                        onAskForProposal?(reviseText)
                    }
                    .help("Ask \(friendlyAgent) to suggest clear next steps")

                case let .markDone(title, icon):
                    V2PrimaryButton(
                        title: title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onMarkDone()
                    }
                    .help("Mark this task done")

                case let .archive(title, icon):
                    V2PrimaryButton(
                        title: title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onArchive?()
                    }
                    .help("Archive this task")

                case let .approveHold(title, icon, _):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onHandBack()
                    }
                    .help("Pause this task for now and let \(friendlyAgent) know")

                case let .sendSlack(title, icon):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        if let target = currentSlackDirectSendTarget {
                            onRequestDirectSlackSend?(target.draft, target.workspace)
                        } else {
                            onHandBack()
                        }
                    }

                case let .handSlackToAgent(title, icon):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onHandBack()
                    }

                case let .saveDraftOnly(title, icon):
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : title,
                        systemImage: icon,
                        disabled: busy
                    ) {
                        onHandBack()
                    }

                case .sendEmail:
                    // Plain card with email step but no structured draft: honest agent hand-off
                    V2PrimaryButton(
                        title: isSubmittingDecision ? "Sending…" : "Approve & let \(friendlyAgent) handle it",
                        systemImage: "sparkles",
                        disabled: busy
                    ) {
                        onHandBack()
                    }

                case .answerDecision, .none:
                    EmptyView()
                }

                V2SecondaryButton(
                    title: "Ask for changes",
                    systemImage: "arrow.uturn.left",
                    disabled: busy || !hasNotionPage
                ) {
                    onRevise()
                }
                .help("Ask \(friendlyAgent) to update this plan")

                V2DestructiveGhostButton(
                    title: "Discard",
                    disabled: busy
                ) {
                    onDiscard()
                }
                .help("Discard this task and let \(friendlyAgent) know")

                if showSaveEdits {
                    V2SecondaryButton(
                        title: isSavingEdits ? "Saving…" : "Save changes",
                        systemImage: "checkmark.circle",
                        compact: true,
                        disabled: busy
                    ) {
                        onSave()
                    }
                    .help("Save your changes (keeps a copy of the original draft)")
                }
            }

            if let feedbackPill {
                V2DecisionFeedbackPill(state: feedbackPill)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(V2Theme.surface)
    }

    private func beginPlainEdit(_ text: String) {
        plainEditDraft = text
        editingPlainAction = true
        plainFocusNonce += 1
    }

    private func commitPendingRecipients() {
        guard var current = draftAction, case var .email(d) = current.kind else { return }
        var changed = false
        let extraTo = V2DraftParser.splitRecipients(pendingToInput)
        if !extraTo.isEmpty {
            d.to.append(contentsOf: extraTo)
            pendingToInput = ""
            changed = true
        }
        let extraCc = V2DraftParser.splitRecipients(pendingCcInput)
        if !extraCc.isEmpty {
            d.cc.append(contentsOf: extraCc)
            pendingCcInput = ""
            changed = true
        }
        let extraBcc = V2DraftParser.splitRecipients(pendingBccInput)
        if !extraBcc.isEmpty {
            d.bcc.append(contentsOf: extraBcc)
            pendingBccInput = ""
            changed = true
        }
        if changed {
            current.kind = .email(d)
            draftAction = current
        }
    }

    private func labelHeader(_ title: String) -> some View {
        Text(title)
            .font(V2Theme.sectionHeader)
            .tracking(0.6)
            .foregroundStyle(V2Theme.textTertiary)
    }
}

// MARK: - Decision Feedback Confirmation Pill

struct V2DecisionFeedbackPill: View {
    let state: V2FeedbackPillState

    private var tint: Color {
        switch state.tone {
        case .success: return V2Theme.doneGreen
        case .neutral: return V2Theme.textSecondary
        case .warning: return V2Theme.revisionOrange
        case .destructive: return V2Theme.dangerRed
        }
    }

    private var iconName: String {
        switch state.tone {
        case .success: return "checkmark.circle.fill"
        case .neutral: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .destructive: return "xmark.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 11.5, weight: .semibold))
            Text(V2PlainText.humanize(state.text))
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(Color.clear, in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 1))
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
}

// MARK: - Collapsible "Following up on" Thread Context Box

struct V2FollowingUpContextBox: View {
    let context: V2ThreadContextSummary
    @Binding var isExpanded: Bool
    var compact: Bool = false

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(V2Theme.snappy) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)

                    Text("Following up on")
                        .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)

                    Text("·")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)

                    Text(V2PlainText.humanize(context.collapsedSummary))
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, compact ? 7.5 : 8.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                withAnimation(V2Theme.snappy) { hovered = inside }
            }

            if isExpanded {
                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    if !context.formattedLastFrom.isEmpty || !context.lastDateLabel.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if !context.formattedLastFrom.isEmpty {
                                Text("Last message from")
                                    .font(V2Theme.micro)
                                    .foregroundStyle(V2Theme.textTertiary)
                                Text(context.formattedLastFrom)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            if !context.lastDateLabel.isEmpty {
                                Text(context.lastDateLabel)
                                    .font(V2Theme.micro.monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .fixedSize()
                            }
                        }
                    }

                    if !context.snippet.isEmpty {
                        Text(V2PlainText.humanize(context.snippet))
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let originalAsk = context.originalAsk, !originalAsk.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("WHAT THEY ASKED")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.5)
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(V2PlainText.humanize(originalAsk))
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(V2Theme.textSecondary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 2)
                    }

                    if let gmailURL = context.gmailURL {
                        HStack {
                            V2LinkPill(
                                url: gmailURL,
                                label: "Open in Gmail",
                                systemImage: "arrow.up.right"
                            )
                            Spacer()
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
            }
        }
        .background(V2Theme.surface, in: shape)
        .overlay(shape.strokeBorder(hovered && !isExpanded ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
    }
}

// MARK: - Recipient Chips Row (To / Cc / Bcc) with Gmail-style Autocomplete

private struct V2RecipientChipRow: View {
    @Binding var recipients: [String]
    @Binding var pendingInput: String
    let placeholder: String
    let isEnabled: Bool

    @State private var suggestions: [V2ContactSuggestion] = []
    @State private var selectedIndex = 0
    @State private var showDropdown = false
    @State private var debounceTask: Task<Void, Never>?
    @FocusState private var isInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(Array(recipients.enumerated()), id: \.offset) { index, recipient in
                    let isValid = V2RecipientTokenizer.isValidRecipientChip(recipient)
                    HStack(spacing: 5) {
                        Text(recipient)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isValid ? V2Theme.textPrimary : V2Theme.dangerRed)
                            .lineLimit(1)

                        if isEnabled {
                            Button {
                                if recipients.indices.contains(index) {
                                    recipients.remove(at: index)
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(isValid ? V2Theme.textTertiary : V2Theme.dangerRed.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .help("Remove \(recipient)")
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        V2Theme.surface,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            isValid ? V2Theme.borderStrong : V2Theme.dangerRed.opacity(0.55),
                            lineWidth: 1
                        )
                    )
                }

                if isEnabled {
                    TextField(placeholder, text: $pendingInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(V2Theme.textPrimary)
                        .frame(minWidth: 110, maxWidth: 240)
                        .padding(.vertical, 4)
                        .focused($isInputFocused)
                        .onSubmit {
                            if showDropdown, suggestions.indices.contains(selectedIndex) {
                                pickSuggestion(suggestions[selectedIndex])
                            } else {
                                commitInput()
                            }
                        }
                        .onKeyPress(.upArrow) {
                            guard showDropdown, !suggestions.isEmpty else { return .ignored }
                            selectedIndex = (selectedIndex - 1 + suggestions.count) % suggestions.count
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            guard showDropdown, !suggestions.isEmpty else { return .ignored }
                            selectedIndex = (selectedIndex + 1) % suggestions.count
                            return .handled
                        }
                        .onKeyPress(.tab) {
                            guard showDropdown, suggestions.indices.contains(selectedIndex) else { return .ignored }
                            pickSuggestion(suggestions[selectedIndex])
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            guard showDropdown else { return .ignored }
                            closeDropdown()
                            return .handled
                        }
                        .onKeyPress(.delete) {
                            if pendingInput.isEmpty, !recipients.isEmpty {
                                recipients.removeLast()
                                return .handled
                            }
                            return .ignored
                        }
                        .onChange(of: pendingInput) { _, newValue in
                            handleInputChange(newValue)
                        }
                        .onChange(of: isInputFocused) { _, focused in
                            if !focused {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    if !isInputFocused {
                                        closeDropdown()
                                    }
                                }
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isEnabled, showDropdown, !suggestions.isEmpty {
                suggestionDropdown
            }
        }
        .onDisappear {
            debounceTask?.cancel()
        }
    }

    private var suggestionDropdown: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { idx, suggestion in
                suggestionRow(suggestion, isSelected: idx == selectedIndex)
            }
        }
        .padding(4)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, x: 0, y: 4)
    }

    private func suggestionRow(_ suggestion: V2ContactSuggestion, isSelected: Bool) -> some View {
        let hasName = !suggestion.name.isEmpty
        return Button {
            pickSuggestion(suggestion)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: suggestion.primarySource.symbolName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 1) {
                    if hasName {
                        Text(suggestion.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                    }
                    Text(suggestion.email)
                        .font(.system(size: 11.5, weight: hasName ? .regular : .semibold))
                        .foregroundStyle(hasName ? V2Theme.textSecondary : V2Theme.textPrimary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func handleInputChange(_ value: String) {
        if !value.isEmpty {
            V2ContactIndex.shared.requestMacContactsIfNeeded()
        }

        // Tokenise immediately on comma, semicolon, newline, or trailing space after a valid email.
        if value.contains(",") || value.contains(";") || value.contains("\n") || value.contains("\r") {
            commitInput()
            return
        }
        if value.hasSuffix(" ") {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if V2RecipientTokenizer.isValidRecipientChip(trimmed) {
                commitInput()
                return
            }
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            closeDropdown()
            return
        }

        debounceTask?.cancel()
        let existingEmails = Set(recipients.compactMap { V2RecipientTokenizer.canonicalEmail(from: $0) })
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let hits = V2ContactIndex.shared.suggest(query: trimmed, excluding: existingEmails, limit: 8)
            await MainActor.run {
                suggestions = hits
                selectedIndex = 0
                showDropdown = !hits.isEmpty && isInputFocused
            }
        }
    }

    private func pickSuggestion(_ suggestion: V2ContactSuggestion) {
        let chip = suggestion.chipDisplayValue
        let canonical = suggestion.email.lowercased()
        let alreadyPresent = recipients.contains { V2RecipientTokenizer.canonicalEmail(from: $0) == canonical }
        if !alreadyPresent {
            recipients.append(chip)
        }
        pendingInput = ""
        closeDropdown()
    }

    private func commitInput() {
        let items = V2RecipientTokenizer.tokenize(pendingInput)
        guard !items.isEmpty else {
            pendingInput = ""
            closeDropdown()
            return
        }
        for item in items {
            if let canonical = V2RecipientTokenizer.canonicalEmail(from: item) {
                let alreadyPresent = recipients.contains { V2RecipientTokenizer.canonicalEmail(from: $0) == canonical }
                if !alreadyPresent {
                    recipients.append(item)
                }
            } else {
                recipients.append(item)
            }
        }
        pendingInput = ""
        closeDropdown()
    }

    private func closeDropdown() {
        debounceTask?.cancel()
        showDropdown = false
        suggestions = []
        selectedIndex = 0
    }
}

// MARK: - Reusable Growing Multiline Text Editor (NSTextView-backed)

final class V2DraftNSTextView: NSTextView {
    var allowProgrammaticFocus = false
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
        if event.keyCode == 53 && !hasMarkedText() {
            window?.makeFirstResponder(nil)
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let inInitialSuppressWindow = !allowProgrammaticFocus && Date() < suppressAutoFocusUntil
        if inInitialSuppressWindow && !isUserInitiatedFocus() {
            return false
        }
        allowProgrammaticFocus = false
        return super.becomeFirstResponder()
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textColor = V2Theme.textPrimaryNSColor
        insertionPointColor = V2Theme.insertionPointNSColor
        typingAttributes = Self.editorAttributes()
        needsDisplay = true
    }

    static func editorAttributes() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        return [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: V2Theme.textPrimaryNSColor,
            .paragraphStyle: style
        ]
    }
}

struct V2GrowingTextEditor: NSViewRepresentable {
    @Binding var text: String
    var minHeight: CGFloat = 220
    var isEnabled: Bool = true
    var focusNonce: Int = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = V2DraftNSTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        textView.textColor = V2Theme.textPrimaryNSColor
        textView.insertionPointColor = V2Theme.insertionPointNSColor
        textView.defaultParagraphStyle = {
            let s = NSMutableParagraphStyle()
            s.lineSpacing = 4
            return s
        }()
        textView.typingAttributes = V2DraftNSTextView.editorAttributes()
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = text

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastFocusNonce = focusNonce
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.isEditable = isEnabled
        textView.textColor = V2Theme.textPrimaryNSColor
        textView.insertionPointColor = V2Theme.insertionPointNSColor
        if !context.coordinator.isUpdatingFromDelegate && !textView.hasMarkedText() && textView.string != text {
            textView.string = text
            textView.typingAttributes = V2DraftNSTextView.editorAttributes()
            scrollView.invalidateIntrinsicContentSize()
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 520
        guard let textView = context.coordinator.textView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else {
            return CGSize(width: width, height: minHeight)
        }
        let targetWidth = max(120, width - 12)
        if abs(container.containerSize.width - targetWidth) > 0.5 {
            container.containerSize = NSSize(width: targetWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).height + 20
        return CGSize(width: width, height: max(minHeight, ceil(used)))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: V2GrowingTextEditor
        weak var textView: V2DraftNSTextView?
        var lastFocusNonce: Int = 0
        var isUpdatingFromDelegate = false

        init(_ parent: V2GrowingTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            isUpdatingFromDelegate = true
            parent.text = tv.string
            isUpdatingFromDelegate = false
            tv.enclosingScrollView?.invalidateIntrinsicContentSize()
        }
    }
}

// MARK: - Supporting Subcards (Agent's Take, Next Steps, Links, Status Menu)

struct V2AgentTakeCard: View {
    let points: [String]
    var compact: Bool = false
    var allowInlineCTA: Bool = false
    var recommendedCTA: V2PrimaryCTA? = nil
    var busy: Bool = false
    var hasNotionPage: Bool = false
    var onMarkDone: (() -> Void)? = nil
    var onArchive: (() -> Void)? = nil
    var onRevise: (() -> Void)? = nil

    @State private var showAllContext = false

    private var showsInlineRecommendationBar: Bool {
        guard (!compact || allowInlineCTA), let cta = recommendedCTA else { return false }
        switch cta {
        case .markDone, .archive:
            return true
        default:
            return false
        }
    }

    private func isHighlightedProposal(_ point: String) -> Bool {
        let low = point.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return low.hasPrefix("proactive idea")
            || low.hasPrefix("proactive suggestion")
            || low.hasPrefix("best play")
            || low.hasPrefix("recommendation:")
            || low.hasPrefix("my recommendation")
            || low.hasPrefix("decision needed:")
            || low.hasPrefix("decision for you:")
            || low.hasPrefix("decision requested:")
            || low.hasPrefix("verdict:")
    }

    private static func isReadyBoilerplatePoint(_ point: String) -> Bool {
        let low = point.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return low.hasPrefix("ready to send: nothing has been sent")
            || low.hasPrefix("ready for review: nothing has been sent")
    }

    static func hasVisibleContent(
        points: [String],
        compact: Bool,
        allowInlineCTA: Bool,
        recommendedCTA: V2PrimaryCTA?
    ) -> Bool {
        if points.contains(where: { !isReadyBoilerplatePoint($0) }) {
            return true
        }
        guard (!compact || allowInlineCTA), let cta = recommendedCTA else { return false }
        switch cta {
        case .markDone, .archive:
            return true
        default:
            return false
        }
    }

    private func isReadyBoilerplate(_ point: String) -> Bool {
        Self.isReadyBoilerplatePoint(point)
    }

    var body: some View {
        let filtered = points.filter { !isReadyBoilerplate($0) }
        let proposals = filtered.filter { isHighlightedProposal($0) }
        let contextPoints = filtered.filter { !isHighlightedProposal($0) }
        let visibleContext = (compact && !showAllContext && contextPoints.count > 4)
            ? Array(contextPoints.prefix(3))
            : contextPoints

        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            if !proposals.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("PROPOSED & RECOMMENDED")
                        .font(V2Theme.sectionHeader)
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.focusBlue)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(proposals.enumerated()), id: \.offset) { _, point in
                            let parsed = V2TextHelpers.links(in: point)
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: "lightbulb.fill")
                                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.focusBlue)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(V2RichMarkdownParser.inlineAttributed(parsed.text, autoBoldLeadIn: true))
                                        .font(compact ? .system(size: 13) : V2Theme.bodyRegular)
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .lineSpacing(compact ? 3.5 : 4.5)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if !parsed.urls.isEmpty {
                                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                            ForEach(parsed.urls, id: \.self) { url in
                                                V2LinkPill(url: url)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(compact ? 10 : 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(V2Theme.focusBlue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(V2Theme.focusBlue.opacity(0.30), lineWidth: 1)
                            )
                        }
                    }
                }
            }

            if !contextPoints.isEmpty || showsInlineRecommendationBar {
                VStack(alignment: .leading, spacing: 8) {
                    Text(proposals.isEmpty ? "WHY THIS MATTERS" : "RESEARCH & CONTEXT")
                        .font(V2Theme.sectionHeader)
                        .tracking(0.6)
                        .foregroundStyle(V2Theme.textTertiary)
                    VStack(alignment: .leading, spacing: compact ? 9 : 11) {
                        ForEach(Array(visibleContext.enumerated()), id: \.offset) { _, point in
                            let parsed = V2TextHelpers.links(in: point)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Circle()
                                        .fill(V2Theme.textTertiary)
                                        .frame(width: 4.5, height: 4.5)
                                        .offset(y: -2)
                                    Text(V2RichMarkdownParser.inlineAttributed(parsed.text, autoBoldLeadIn: true))
                                        .font(compact ? .system(size: 13) : V2Theme.bodyRegular)
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .lineSpacing(compact ? 3.5 : 4.5)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if !parsed.urls.isEmpty {
                                    V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                        ForEach(parsed.urls, id: \.self) { url in
                                            V2LinkPill(url: url)
                                        }
                                    }
                                    .padding(.leading, 14)
                                }
                            }
                        }

                        if compact && contextPoints.count > 4 {
                            Button {
                                withAnimation(V2Theme.snappy) {
                                    showAllContext.toggle()
                                }
                            } label: {
                                Text(showAllContext ? "Show fewer details" : "Show \(contextPoints.count - 3) more findings")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.focusBlue)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 14)
                        }

                        if showsInlineRecommendationBar, let cta = recommendedCTA {
                            Rectangle()
                                .fill(V2Theme.border)
                                .frame(height: 1)
                                .padding(.top, 4)

                            HStack(spacing: 8) {
                                switch cta {
                                case let .markDone(title, icon):
                                    V2PrimaryButton(title: title, systemImage: icon, disabled: busy) {
                                        onMarkDone?()
                                    }
                                    .help("Recommended action: mark this task as done")
                                case let .archive(title, icon):
                                    V2PrimaryButton(title: title, systemImage: icon, disabled: busy) {
                                        onArchive?()
                                    }
                                    .help("Recommended action: archive this task")
                                default:
                                    EmptyView()
                                }

                                if let onRevise {
                                    V2SecondaryButton(
                                        title: "Ask for changes",
                                        systemImage: "arrow.uturn.left",
                                        disabled: busy || !hasNotionPage
                                    ) {
                                        onRevise()
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(compact ? 12 : 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }
        }
        .onChange(of: points) { _, _ in
            showAllContext = false
        }
    }
}

struct V2NextStepsCard: View {
    let steps: [String]
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NEXT STEPS")
                .font(V2Theme.sectionHeader)
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, raw in
                    let split = V2TextHelpers.cleanStep(raw)
                    let leadParsed = V2TextHelpers.links(in: split.lead)
                    let bodyParsed = V2TextHelpers.links(in: split.body)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 18, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(V2PlainText.humanize(leadParsed.text))
                                .font(.system(size: 13.5, weight: split.body.isEmpty ? .regular : .medium))
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            let cleanBody = V2PlainText.humanize(bodyParsed.text)
                            if !cleanBody.isEmpty {
                                Text(cleanBody)
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            let allURLs = leadParsed.urls + bodyParsed.urls
                            if !allURLs.isEmpty {
                                V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(allURLs, id: \.self) { url in
                                        V2LinkPill(url: url)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
        }
    }
}

struct V2LinkPill: View {
    let url: URL
    var label: String? = nil
    var systemImage: String = "arrow.up.right"
    @State private var hovered = false

    var body: some View {
        Button {
            guard V2PlainText.isSafeWebOrMailURL(url) else { return }
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(label ?? V2TextHelpers.linkLabel(url))
                    .font(V2Theme.micro)
                    .lineLimit(1)
            }
            .foregroundStyle(hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(hovered ? V2Theme.surfaceRaised : V2Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(hovered ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2StatusMenu: View {
    let current: TodoStatus
    let onSelect: (TodoStatus) -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Menu {
            ForEach(TodoStatus.allCases, id: \.self) { status in
                Button {
                    onSelect(status)
                } label: {
                    if status == current {
                        Label(status.label, systemImage: "checkmark")
                    } else {
                        Text(status.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                V2StatusDot(color: V2Theme.statusColor(current), size: 7)
                Text(current.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .frame(height: 30)
            .padding(.horizontal, 10)
            .background(hovered ? V2Theme.surfaceRaised : V2Theme.surface, in: shape)
            .overlay(shape.strokeBorder(hovered ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
            .contentShape(shape)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

private struct V2AgentNotesDisclosure: View {
    let notes: String
    let informationalFlags: [V2CardFlag]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                if !informationalFlags.isEmpty {
                    ForEach(informationalFlags) { flag in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•")
                                .font(V2Theme.meta)
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(V2PlainText.humanize(flag.text))
                                .font(V2Theme.meta)
                                .foregroundStyle(V2Theme.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                if !notes.isEmpty {
                    Text(V2PlainText.humanize(notes))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyimmglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                Text("Background notes")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
            }
        }
        .tint(V2Theme.textTertiary)
    }
}
#endif
