#if os(macOS)
import AppKit
import Foundation
import Observation
import Shared
import SwiftUI

struct V2EmailConfirmation: Identifiable {
    let id = UUID()
    let email: PreparedEmail
    let revision: Int
    let item: TodoItem
}

struct V2GmailLoadKey: Equatable {
    let itemID: String?
    let account: String?
    var outlookAccount: String? = nil
    let attempt: Int
    let isEmailDraft: Bool
}

/// Coordinates v1-parity direct Gmail sending in TaskBoard v2:
/// verified From aliases, Gmail thread/draft prefill, confirmation preparation,
/// and real delivery through Shared's `GmailSender` and `TaskEmailDelivery`.
@MainActor
@Observable
final class V2DirectSendController {
    static let missingRecipientMessage = "⚠️ Add an email address before sending."

    var aliases: [String] = []
    var reply: GmailReply?
    var loadingGmail = false
    var resolvingRecipients = false
    var threadContext: V2ThreadContextSummary?
    var autoFilledSource: V2RecipientResolutionSource?
    var autoFilledTo: [String] = []
    var autoFilledCc: [String] = []
    var senderError: String?
    var preparing = false
    var sending = false
    var prepareError: String?
    var sendError: String?
    var confirmation: V2EmailConfirmation?
    var sentReceipt: EmailDraftReceipt?
    var showGmailSettings = false
    var loadAttempt = 0
    private var activeTaskID: String?

    private func mergedAliases(gmailAliases: [String]) -> [String] {
        var out = gmailAliases
        if let outlook = OutlookSender.shared.account,
           !out.contains(where: { $0.caseInsensitiveCompare(outlook) == .orderedSame }) {
            out.append(outlook)
        }
        return out
    }

    private var hasAnyMailAccount: Bool {
        V2ConnectionsHelper.readGmailConnectedAccount() != nil || OutlookSender.shared.isConnected
    }

    func reset(for item: TodoItem) {
        activeTaskID = item.id
        aliases = mergedAliases(gmailAliases: GmailSender.shared.cachedVerifiedAliases)
        reply = nil
        loadingGmail = false
        resolvingRecipients = false
        threadContext = nil
        autoFilledSource = nil
        autoFilledTo = []
        autoFilledCc = []
        senderError = nil
        preparing = false
        sending = false
        prepareError = nil
        sendError = nil
        confirmation = nil
        sentReceipt = item.emailDraftState?.receipt
    }

    func clearAutoFillMarker() {
        autoFilledSource = nil
        autoFilledTo = []
        autoFilledCc = []
    }

    func retryGmail(for taskID: String? = nil) {
        if let taskID {
            V2RecipientResolver.shared.clearCache(for: taskID)
        } else {
            V2RecipientResolver.shared.clearAllCache()
        }
        loadAttempt += 1
    }

    func selectedAlias(for draft: V2EditableEmailDraft) -> String? {
        aliases.first { $0.caseInsensitiveCompare(draft.fromAddress) == .orderedSame }
    }

    func effectiveReceipt(for item: TodoItem) -> EmailDraftReceipt? {
        sentReceipt ?? item.emailDraftState?.receipt
    }

    func canDirectSend(
        item: TodoItem,
        draft: V2EditableEmailDraft,
        gmailAccount: String?,
        busy: Bool
    ) -> Bool {
        let mailConnected = (gmailAccount != nil) || OutlookSender.shared.isConnected
        guard mailConnected,
              item.storeRevision != nil,
              item.canReview,
              effectiveReceipt(for: item) == nil,
              selectedAlias(for: draft) != nil,
              senderError == nil,
              !loadingGmail,
              (!resolvingRecipients || !draft.validToAddresses.isEmpty),
              !preparing,
              !sending,
              !busy,
              !draft.validToAddresses.isEmpty,
              confirmation == nil else {
            return false
        }
        return (try? GmailMessage(draft: draft.toEmailDraft(), from: draft.fromAddress)) != nil
    }

    func disabledHint(
        item: TodoItem,
        draft: V2EditableEmailDraft,
        gmailAccount: String?
    ) -> String? {
        if effectiveReceipt(for: item) != nil {
            return nil
        }
        if gmailAccount == nil && !OutlookSender.shared.isConnected {
            return "Connect Gmail or Outlook in Settings to send straight from here."
        }
        if loadingGmail {
            return "Checking your Gmail account…"
        }
        if resolvingRecipients && draft.validToAddresses.isEmpty {
            return "Finding email address…"
        }
        if let senderError {
            return senderError
        }
        if item.storeRevision == nil || !item.canReview {
            return "This email can’t be sent in its current status."
        }
        if selectedAlias(for: draft) == nil {
            return "Pick a verified sender address first."
        }
        if draft.validToAddresses.isEmpty {
            return Self.missingRecipientMessage
        }
        if (try? GmailMessage(draft: draft.toEmailDraft(), from: draft.fromAddress)) == nil {
            return "Add a valid recipient, subject, and message before sending."
        }
        return nil
    }

    func loadGmail(
        item: TodoItem,
        record: TaskRecord?,
        currentDraft: V2EditableEmailDraft?,
        isDirty: Bool,
        userEditedRecipients: @escaping () -> Bool,
        gmailAccount: String?,
        onPrefill: (V2EditableEmailDraft) -> Void
    ) async {
        loadingGmail = false
        resolvingRecipients = false
        if let existing = item.emailDraftState?.receipt {
            sentReceipt = existing
            return
        }
        guard sentReceipt == nil, item.emailDraftState?.dismissed != true else { return }

        aliases = mergedAliases(gmailAliases: GmailSender.shared.cachedVerifiedAliases)
        reply = nil
        senderError = nil
        prepareError = nil
        autoFilledSource = nil
        autoFilledTo = []
        autoFilledCc = []

        guard let currentDraft else {
            threadContext = nil
            return
        }

        let inlineContext = V2ThreadContextSummary.fromDraft(currentDraft)
        threadContext = inlineContext

        let gmailConnected = gmailAccount != nil && V2ConnectionsHelper.readGmailConnectedAccount() != nil
        var allOwnAliasEmails: [String] = []
        if let outlook = OutlookSender.shared.account {
            allOwnAliasEmails.append(outlook)
        }

        if gmailConnected {
            let needsFreshAliases = GmailSender.shared.cachedVerifiedAliases.isEmpty
            if needsFreshAliases {
                loadingGmail = true
            }
            do {
                let rawAliases = try await GmailSender.shared.aliases(forceRefresh: loadAttempt > 0 && needsFreshAliases)
                try Task.checkCancellation()
                let verified = GmailIdentity.choices(rawAliases)
                aliases = mergedAliases(gmailAliases: verified)
                allOwnAliasEmails.append(contentsOf: rawAliases.map(\.sendAsEmail))

                if !verified.contains(where: { $0.caseInsensitiveCompare(GmailIdentity.preferredFrom) == .orderedSame }) && !OutlookSender.shared.isConnected {
                    senderError = V2PlainText.friendlyError(GmailSendingError.missingAlias)
                }
            } catch {
                if !Task.isCancelled {
                    aliases = mergedAliases(gmailAliases: [])
                    if !OutlookSender.shared.isConnected {
                        senderError = V2PlainText.friendlyError(error)
                    }
                }
            }
            if !Task.isCancelled {
                loadingGmail = false
            }
            guard !Task.isCancelled else { return }
        }

        // Run recipient & thread context resolution (uses Gmail only if connected and healthy; never triggers auth)
        let canQueryGmail = gmailConnected && senderError == nil
        let needsResolution = currentDraft.validToAddresses.isEmpty
            || canQueryGmail && (currentDraft.threadID != nil || currentDraft.replyToMessageID != nil || item.gmailDraftLink != nil || !V2RecipientResolver.stripSubjectPrefixes(currentDraft.subject).isEmpty)

        guard needsResolution else { return }

        resolvingRecipients = true
        defer { if !Task.isCancelled { resolvingRecipients = false } }

        let resolution = await V2RecipientResolver.shared.resolve(
            item: item,
            record: record,
            draft: currentDraft,
            ownAliases: allOwnAliasEmails,
            gmailConnected: canQueryGmail
        )
        guard !Task.isCancelled else { return }

        // Merge resolved context with any inline context from the draft
        if let resolvedContext = resolution.context {
            if let inlineAsk = inlineContext?.originalAsk, resolvedContext.originalAsk == nil {
                threadContext = V2ThreadContextSummary(
                    threadID: resolvedContext.threadID ?? inlineContext?.threadID,
                    lastFromName: resolvedContext.lastFromName,
                    lastFromEmail: resolvedContext.lastFromEmail,
                    lastDate: resolvedContext.lastDate,
                    lastDateLabel: resolvedContext.lastDateLabel,
                    snippet: resolvedContext.snippet,
                    whoWroteLast: resolvedContext.whoWroteLast,
                    originalAsk: inlineAsk
                )
            } else {
                threadContext = resolvedContext
            }
        } else if let resolvedTID = resolution.threadID, let inlineContext, inlineContext.threadID == nil {
            threadContext = V2ThreadContextSummary(
                threadID: resolvedTID,
                lastFromName: inlineContext.lastFromName,
                lastFromEmail: inlineContext.lastFromEmail,
                lastDate: inlineContext.lastDate,
                lastDateLabel: inlineContext.lastDateLabel,
                snippet: inlineContext.snippet,
                whoWroteLast: inlineContext.whoWroteLast,
                originalAsk: inlineContext.originalAsk
            )
        }

        reply = resolution.reply

        var updated = currentDraft
        var didChangeDraft = false

        if !isDirty && !userEditedRecipients() && updated.validToAddresses.isEmpty && !resolution.to.isEmpty {
            updated.to = resolution.to
            autoFilledSource = resolution.source
            autoFilledTo = resolution.to
            didChangeDraft = true
            if updated.cc.isEmpty && !resolution.cc.isEmpty {
                updated.cc = resolution.cc
                autoFilledCc = resolution.cc
            }
        }

        if !isDirty && updated.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let suggestion = resolution.subjectSuggestion, !suggestion.isEmpty {
            updated.subject = suggestion
            didChangeDraft = true
        }

        if let resolvedTID = resolution.threadID, updated.threadID == nil {
            updated.threadID = resolvedTID
            didChangeDraft = true
        }

        if didChangeDraft {
            onPrefill(updated)
        }

        // Fallback reply lookup by subject if resolver didn't already supply a GmailReply
        if canQueryGmail && reply == nil,
           !updated.validToAddresses.isEmpty,
           updated.subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("re:") {
            if let fallbackReply = try? await GmailSender.shared.originalReply(for: updated.toEmailDraft()),
               !Task.isCancelled {
                reply = fallbackReply
            }
        }
    }

    func prepare(
        item: TodoItem,
        draft: V2EditableEmailDraft,
        gmailAccount: String?,
        model: V2Model
    ) {
        guard !preparing, !sending, confirmation == nil else { return }
        prepareError = nil
        sendError = nil

        let latestItem = model.items.first(where: { $0.id == item.id }) ?? item

        if let existing = latestItem.emailDraftState?.receipt {
            sentReceipt = existing
            prepareError = GmailSendingError.duplicate.localizedDescription
            return
        }

        let needsLazyAliasFetch = aliases.isEmpty && gmailAccount != nil && senderError == nil && !loadingGmail
        guard let revision = latestItem.storeRevision else {
            prepareError = disabledHint(item: latestItem, draft: draft, gmailAccount: gmailAccount)
                ?? GmailSendingError.invalidDraft.localizedDescription
            return
        }
        if !needsLazyAliasFetch {
            guard canDirectSend(item: latestItem, draft: draft, gmailAccount: gmailAccount, busy: false) else {
                prepareError = disabledHint(item: latestItem, draft: draft, gmailAccount: gmailAccount)
                    ?? GmailSendingError.invalidDraft.localizedDescription
                return
            }
        } else {
            guard latestItem.canReview,
                  !draft.validToAddresses.isEmpty,
                  (try? GmailMessage(draft: draft.toEmailDraft(), from: draft.fromAddress)) != nil else {
                prepareError = disabledHint(item: latestItem, draft: draft, gmailAccount: gmailAccount)
                    ?? GmailSendingError.invalidDraft.localizedDescription
                return
            }
        }

        let initialDraft = draft
        let originalStoreDraft = latestItem.structuredAction?.email

        preparing = true
        activeTaskID = latestItem.id
        let expectedTaskID = latestItem.id
        let resolvedReply = reply
        let hasDraftLink = latestItem.gmailDraftLink != nil

        Task {
            defer {
                if activeTaskID == expectedTaskID {
                    preparing = false
                }
            }
            do {
                var effectiveDraft = initialDraft
                if needsLazyAliasFetch {
                    let rawAliases = try await GmailSender.shared.aliases()
                    guard activeTaskID == expectedTaskID else { return }
                    let verified = GmailIdentity.choices(rawAliases)
                    aliases = verified
                    guard verified.contains(where: { $0.caseInsensitiveCompare(GmailIdentity.preferredFrom) == .orderedSame }) else {
                        senderError = V2PlainText.friendlyError(GmailSendingError.missingAlias)
                        prepareError = senderError
                        return
                    }
                    if selectedAlias(for: effectiveDraft) == nil, let preferred = verified.first {
                        effectiveDraft.from = preferred
                    }
                    guard selectedAlias(for: effectiveDraft) != nil else {
                        prepareError = "Pick a verified sender address first."
                        return
                    }
                }

                let emailDraft = effectiveDraft.toEmailDraft()
                let targetState: EmailDraftState? = (emailDraft == originalStoreDraft) ? nil : EmailDraftState(draft: emailDraft)
                let needsSaveDraft = latestItem.emailDraftState != targetState

                var reviewed = latestItem
                var activeRevision = revision
                if needsSaveDraft {
                    try await Task.detached(priority: .userInitiated) {
                        try TaskStore.openLive().saveEmailDraft(
                            item: latestItem,
                            replacing: latestItem.emailDraftState,
                            with: targetState
                        )
                    }.value
                    reviewed.emailDraftState = targetState
                    await model.refreshAsync()
                    if let refreshed = model.items.first(where: { $0.id == latestItem.id }),
                       refreshed.proposedAction == latestItem.proposedAction,
                       refreshed.emailDraftState == targetState,
                       let refreshedRev = refreshed.storeRevision {
                        activeRevision = refreshedRev
                    }
                }
                let isOutlookSend = OutlookIdentity.isOutlookAddress(
                    emailDraft.from,
                    connectedAccount: OutlookSender.shared.account
                ) && OutlookSender.shared.isConnected
                let prepared: PreparedEmail
                if isOutlookSend {
                    prepared = try await OutlookSender.shared.prepare(emailDraft)
                } else if let resolvedReply {
                    prepared = try await GmailSender.shared.prepare(emailDraft, reply: resolvedReply)
                } else if !hasDraftLink,
                          emailDraft.subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("re:") {
                    prepared = try await GmailSender.shared.prepare(emailDraft)
                } else {
                    prepared = try await GmailSender.shared.prepare(emailDraft, reply: nil)
                }
                guard activeTaskID == expectedTaskID else { return }
                confirmation = V2EmailConfirmation(email: prepared, revision: activeRevision, item: reviewed)
            } catch {
                guard activeTaskID == expectedTaskID else { return }
                prepareError = V2PlainText.friendlyError(error)
            }
        }
    }

    func confirmSend(
        _ review: V2EmailConfirmation,
        model: V2Model,
        onDelivered: @escaping @MainActor (V2EmailConfirmation, EmailDraftReceipt) async -> Void
    ) {
        guard !sending, sendError == nil else { return }
        let expectedTaskID = review.item.id
        sending = true

        Task {
            do {
                let store: TaskStore = try await Task.detached(priority: .userInitiated) {
                    try TaskStore.openLive()
                }.value
                // Final defensive scrub right before send: remove any remaining draft meta lines at top/bottom of body.
                let originalMessage = review.email.message
                let scrubbedBody = V2DraftParser.scrubEmailMetaLines(from: originalMessage.body)
                let finalEmail: PreparedEmail
                if scrubbedBody != originalMessage.body {
                    let scrubbedDraft = EmailDraft(
                        to: originalMessage.to.joined(separator: ", "),
                        subject: originalMessage.subject,
                        body: scrubbedBody,
                        cc: originalMessage.cc.joined(separator: ", "),
                        bcc: originalMessage.bcc.joined(separator: ", "),
                        from: originalMessage.from
                    )
                    let scrubbedMessage = try GmailMessage(draft: scrubbedDraft, from: originalMessage.from)
                    finalEmail = PreparedEmail(message: scrubbedMessage, reply: review.email.reply)
                } else {
                    finalEmail = review.email
                }
                let useOutlook = OutlookIdentity.isOutlookAddress(
                    finalEmail.message.from,
                    connectedAccount: OutlookSender.shared.account
                ) && OutlookSender.shared.isConnected
                let receipt: EmailDraftReceipt
                if useOutlook {
                    let delivery = TaskEmailDelivery(sender: OutlookSender.shared, store: store)
                    receipt = try await delivery.send(finalEmail, reviewed: review.item, revision: review.revision)
                } else {
                    let delivery = TaskEmailDelivery(sender: GmailSender.shared, store: store)
                    receipt = try await delivery.send(finalEmail, reviewed: review.item, revision: review.revision)
                }
                if activeTaskID == expectedTaskID {
                    sending = false
                    sentReceipt = receipt
                    confirmation = nil
                }
                await model.refreshAsync()
                await onDelivered(review, receipt)
            } catch {
                if activeTaskID == expectedTaskID {
                    sending = false
                    sendError = V2PlainText.friendlyError(error)
                }
            }
        }
    }

    func dismissConfirmation() {
        guard !sending else { return }
        confirmation = nil
        sendError = nil
    }

    static func sentDecisionText(for mail: GmailMessage) -> String {
        var lines: [String] = [
            "From: \(mail.fromHeader)",
            "To: \(mail.to.joined(separator: ", "))"
        ]
        if !mail.cc.isEmpty {
            lines.append("Cc: \(mail.cc.joined(separator: ", "))")
        }
        if !mail.bcc.isEmpty {
            lines.append("Bcc: \(mail.bcc.joined(separator: ", "))")
        }
        lines.append("Subject: \(mail.subject)")
        lines.append("")
        lines.append(mail.body.trimmingCharacters(in: .whitespacesAndNewlines))
        return lines.joined(separator: "\n")
    }

    static func localSentLabel(_ date: Date) -> String {
        var format = Date.FormatStyle()
        format.timeZone = TimeZone(identifier: "UTC") ?? .current
        return "Sent " + date.formatted(format.hour().minute()) + ""
    }
}

// MARK: - V2 Confirmation Sheet (v1 Field Parity in V2Theme)

struct V2EmailConfirmationSheet: View {
    let review: V2EmailConfirmation
    let sending: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let mail = review.email.message

        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                let isOutlook = OutlookIdentity.isOutlookAddress(mail.from, connectedAccount: OutlookSender.shared.account)
                if isOutlook {
                    Image(systemName: "envelope.badge.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color(red: 0.06, green: 0.45, blue: 0.84))
                } else {
                    V2SourceIconView(.gmail, size: 17)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("✉️ Confirm email")
                        .font(V2Theme.titleLarge)
                        .foregroundStyle(V2Theme.textPrimary)
                    Text(isOutlook ? "This will send right away from Outlook (\(mail.from))." : "This will send right away from Gmail.")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Fields card
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    fieldRow("From", value: mail.fromHeader)
                    fieldRow("To", value: mail.to.joined(separator: ", "))
                    fieldRow("Cc", value: mail.cc.isEmpty ? "None" : mail.cc.joined(separator: ", "))
                    fieldRow("Bcc", value: mail.bcc.isEmpty ? "None" : mail.bcc.joined(separator: ", "))
                    fieldRow("Subject", value: mail.subject)
                    if let reply = review.email.reply {
                        fieldRow("Replying to", value: reply.subject)
                    } else {
                        fieldRow("Email type", value: "New email")
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                // Body preview
                ScrollView(.vertical, showsIndicators: true) {
                    Text(mail.body)
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(minHeight: 120, maxHeight: 250)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                if let errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.dangerRed)
                            .padding(.top, 1)
                        Text(V2PlainText.humanize(errorMessage))
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.dangerRed)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.dangerRed.opacity(0.25), lineWidth: 1))
                }
            }
            .padding(20)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            // Footer
            HStack(spacing: 10) {
                if sending {
                    ProgressView()
                        .controlSize(.small)
                    Text("Sending...")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
                V2GhostButton(
                    title: errorMessage == nil ? "Cancel" : "Close",
                    disabled: sending
                ) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                V2PrimaryButton(
                    title: sending ? "Sending..." : "Send email",
                    systemImage: "envelope.fill",
                    disabled: sending || errorMessage != nil
                ) {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(V2Theme.surfaceSubtle)
        }
        .frame(width: 540)
        .background(V2Theme.sidebarBackground)
    }

    private func fieldRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Collapsed Sent Email Receipt Card

struct V2SentEmailReceiptCard: View {
    let receipt: EmailDraftReceipt
    let feedbackPill: V2FeedbackPillState?
    var gmailURL: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                V2SourceIconView(.gmail, size: 15)
                Text("✅ Email sent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                V2Chip(
                    text: V2DirectSendController.localSentLabel(receipt.at),
                    color: V2Theme.doneGreen,
                    background: V2Theme.doneGreen.opacity(0.13),
                    border: V2Theme.doneGreen.opacity(0.30),
                    systemImage: "checkmark.circle.fill"
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 7) {
                receiptRow("To", value: receipt.to.joined(separator: ", "))
                if !receipt.cc.isEmpty {
                    receiptRow("Cc", value: receipt.cc.joined(separator: ", "))
                }
                if !receipt.bcc.isEmpty {
                    receiptRow("Bcc", value: receipt.bcc.joined(separator: ", "))
                }
                receiptRow("Subject", value: receipt.subject)
                if let gmailURL {
                    HStack {
                        V2LinkPill(
                            url: gmailURL,
                            label: "Open in Gmail",
                            systemImage: "arrow.up.right.square"
                        )
                        Spacer()
                    }
                    .padding(.top, 4)
                }
            }
            .padding(16)

            if let feedbackPill {
                Rectangle().fill(V2Theme.border).frame(height: 1)
                HStack {
                    V2DecisionFeedbackPill(state: feedbackPill)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(V2Theme.surfaceSubtle)
            }
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.doneGreen.opacity(0.32), lineWidth: 1))
        .shadow(color: V2Theme.cardShadow, radius: 8, y: 2)
    }

    private func receiptRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Gmail Connection Sheet (Wraps Shared's GmailSettingsSection)

struct V2GmailSettingsSheet: View {
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    V2SourceIconView(.gmail, size: 16)
                    Text("Gmail account")
                        .font(V2Theme.titleMedium)
                        .foregroundStyle(V2Theme.textPrimary)
                }
                Spacer()
                V2PrimaryButton(title: "Done") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            Form {
                GmailSettingsSection()
            }
            .formStyle(.grouped)
            .frame(minWidth: 420, minHeight: 220)
        }
        .background(V2Theme.sidebarBackground)
    }
}
#endif
