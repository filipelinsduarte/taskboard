#if os(macOS)
import AppKit
import Shared
import SwiftUI

// MARK: - Pending Confirmation Sheet Models

struct V2StripeConfirmationRequest: Identifiable, Equatable {
    let id = UUID()
    let step: V2ActionStep
    let details: V2StripeDetails
    let agentName: String
    let isSingleStepOnly: Bool
}

struct V2MultiStepConfirmationRequest: Identifiable, Equatable {
    let id = UUID()
    let steps: [V2ActionStep]
    let agentName: String
    let combinedStripeDetails: V2StripeDetails?
}

// MARK: - Stripe Confirmation Sheet

struct V2StripeConfirmationSheet: View {
    let request: V2StripeConfirmationRequest
    let busy: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "creditcard.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(V2Theme.revisionOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.details.operation.primaryButtonTitle)
                        .font(V2Theme.titleLarge)
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("Ask \(V2PlainText.friendlyAgentName(request.agentName)) to update Stripe")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 14) {
                // Mandatory honesty notice
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.revisionOrange)
                        .padding(.top, 1)
                    Text("TaskBoard won’t change Stripe directly. When you approve, \(V2PlainText.friendlyAgentName(request.agentName)) will make the update and report back.")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.30), lineWidth: 1))

                // Parsed Stripe identifiers & amounts
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("Action", value: V2PlainText.humanize(request.step.title))
                    detailRow(
                        "Invoice",
                        value: request.details.invoiceIDs.isEmpty ? "Not listed" : request.details.invoiceIDs.joined(separator: ", ")
                    )
                    if !request.details.subscriptionIDs.isEmpty {
                        detailRow("Subscription", value: request.details.subscriptionIDs.joined(separator: ", "))
                    }
                    detailRow(
                        "Amount",
                        value: request.details.amounts.isEmpty ? "Not listed" : request.details.amounts.joined(separator: ", ")
                    )
                    detailRow("Handled by", value: V2PlainText.friendlyAgentName(request.agentName))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
            }
            .padding(20)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 10) {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Sending to \(V2PlainText.friendlyAgentName(request.agentName))…")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
                V2GhostButton(title: "Cancel", disabled: busy) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                V2PrimaryButton(
                    title: busy ? "Sending…" : request.details.operation.primaryButtonTitle,
                    systemImage: "creditcard.fill",
                    disabled: busy
                ) {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(V2Theme.surfaceSubtle)
        }
        .frame(width: 520)
        .background(V2Theme.sidebarBackground)
    }

    private func detailRow(_ label: String, value: String) -> some View {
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

// MARK: - Multi-Step Confirmation Sheet

struct V2MultiStepConfirmationSheet: View {
    let request: V2MultiStepConfirmationRequest
    let busy: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "checklist")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve all \(request.steps.count) steps")
                        .font(V2Theme.titleLarge)
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("Review what \(V2PlainText.friendlyAgentName(request.agentName)) will do once you approve.")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    if let stripe = request.combinedStripeDetails {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "creditcard.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(V2Theme.revisionOrange)
                                    .padding(.top, 2)
                                Text("TaskBoard won’t change Stripe directly. When you approve, \(V2PlainText.friendlyAgentName(request.agentName)) will make the update and report back.")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !stripe.summaryLine.isEmpty {
                                Text(stripe.summaryLine)
                                    .font(V2Theme.meta)
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .padding(.leading, 20)
                            }
                            if request.steps.contains(where: { $0.type == .sendEmail }) {
                                Text("The email will only go out after the invoice updates are confirmed.")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .padding(.leading, 20)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.30), lineWidth: 1))
                    } else if request.steps.contains(where: { $0.type == .sendEmail && $0.hasDependencies }) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(V2Theme.revisionOrange)
                                .padding(.top, 2)
                            Text("The email will only go out after the earlier steps are confirmed.")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(V2Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.30), lineWidth: 1))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(request.steps) { step in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(step.index).")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .frame(width: 18, alignment: .trailing)
                                    .padding(.top, 2)

                                Image(systemName: step.type.symbolName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(V2TypedStepsCard.tint(for: step.type))
                                    .frame(width: 18)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        V2Chip(
                                            text: step.type.label,
                                            color: V2TypedStepsCard.tint(for: step.type),
                                            background: V2TypedStepsCard.tint(for: step.type).opacity(0.12),
                                            border: V2TypedStepsCard.tint(for: step.type).opacity(0.28)
                                        )
                                        if let target = step.target, !target.isEmpty {
                                            Text(target)
                                                .font(V2Theme.micro)
                                                .foregroundStyle(V2Theme.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Text(V2PlainText.humanize(step.effectDescription(agentName: request.agentName), agentName: request.agentName))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if let depCaption = step.dependencyCaption {
                                        HStack(spacing: 4) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 10, weight: .semibold))
                                            Text(depCaption)
                                                .font(V2Theme.micro)
                                        }
                                        .foregroundStyle(V2Theme.revisionOrange)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }
                .padding(20)
            }
            .frame(maxHeight: 380)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 10) {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Sending to \(V2PlainText.friendlyAgentName(request.agentName))…")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
                V2GhostButton(title: "Cancel", disabled: busy) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                V2PrimaryButton(
                    title: busy ? "Sending…" : "Approve all \(request.steps.count) steps",
                    systemImage: "checklist",
                    disabled: busy
                ) {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(V2Theme.surfaceSubtle)
        }
        .frame(width: 560)
        .background(V2Theme.sidebarBackground)
    }
}

// MARK: - Typed Action Steps Card

struct V2TypedStepsCard: View {
    let steps: [V2ActionStep]
    let stage: V2TaskActionStage
    let agentName: String
    let hasEditableEmailDraft: Bool
    let canDirectSendEmail: Bool
    var hasEditableSlackDraft: Bool = false
    var canDirectSendSlack: Bool = false
    let busy: Bool
    var liveStatus: V2LiveCardStatus = .empty
    var approvedAt: Date? = nil
    var highlightedStepIndex: Int? = nil
    let onApproveStep: (V2ActionStep) -> Void
    let onDirectSendEmailStep: () -> Void
    var onDirectSendSlackStep: (() -> Void)? = nil
    let onMarkDoneStep: () -> Void
    var onArchiveStep: (() -> Void)? = nil

    static func tint(for type: V2ActionStepType) -> Color {
        switch type {
        case .sendEmail: return V2Theme.focusBlue
        case .sendSlack: return V2Theme.statusColor(.waiting)
        case .stripeAction: return V2Theme.revisionOrange
        case .approveAgentPlan: return V2Theme.textSecondary
        case .replyDraftOnly: return V2Theme.textSecondary
        case .decision, .agentQuestion: return V2Theme.revisionOrange
        case .markDone: return V2Theme.doneGreen
        case .archive: return V2Theme.textSecondary
        case .hold: return V2Theme.statusColor(.scheduled)
        }
    }

    static func stateTint(for state: V2ActionStepState) -> Color {
        switch state {
        case .proposed: return V2Theme.textSecondary
        case .approved: return V2Theme.focusBlue
        case .inProgress: return V2Theme.focusBlue
        case .done: return V2Theme.doneGreen
        case .failed: return V2Theme.dangerRed
        }
    }

    var body: some View {
        let showPerStepButtons = (steps.count > 1 || steps.contains(where: \.hasDependencies)) && (stage == .needsReview || stage == .readyForFinalReview)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(stage == .approvedWorking ? "PROGRESS" : "STEPS")
                    .font(V2Theme.sectionHeader)
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)

                Text("\(steps.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(V2Theme.pillTrackBackground, in: Capsule())

                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(steps) { step in
                    stepRow(step, showButton: showPerStepButtons)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
        }
    }

    private func stepRow(_ step: V2ActionStep, showButton: Bool) -> some View {
        let tint = Self.tint(for: step.type)
        let stateTint = Self.stateTint(for: step.state)
        let isFinalReadyEmail = step.type == .sendEmail && hasEditableEmailDraft
        let isDirectSendSlack = step.type == .sendSlack && hasEditableSlackDraft && canDirectSendSlack
        let recipientFirst = V2ActionClassifier.firstNameFromText(step.target ?? "")
        let liveUpdate = liveStatus.update(forStep: step.index, cardIDs: step.dependsOnCardIDs)
        let isEffectivelyDone = step.state == .done || liveUpdate?.status == .done

        return HStack(alignment: .top, spacing: 10) {
            Text("\(step.index).")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 18, alignment: .trailing)
                .padding(.top, 2)

            Image(systemName: step.type.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 16)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    V2Chip(
                        text: step.type.label,
                        color: tint,
                        background: tint.opacity(0.12),
                        border: tint.opacity(0.28)
                    )
                    liveStatusChip(step: step, liveUpdate: liveUpdate, fallbackTint: stateTint)
                    if let target = step.target, !target.isEmpty {
                        Text(target)
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Text(V2RichMarkdownParser.inlineAttributed(
                    V2StructuredPlanParser.cleanStepText(step.title),
                    agentName: agentName
                ))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if !step.detail.isEmpty {
                    Text(V2PlainText.humanize(step.detail, agentName: agentName))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let depCaption = step.dependencyCaption {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                        Text(depCaption)
                            .font(V2Theme.micro)
                    }
                    .foregroundStyle(V2Theme.revisionOrange)
                }
            }

            Spacer(minLength: 8)

            if showButton && !isEffectivelyDone {
                let blockedReason = step.blockedReason(allSteps: steps, liveStatus: liveStatus)
                let isBlocked = blockedReason != nil
                if isFinalReadyEmail {
                    V2SecondaryButton(
                        title: recipientFirst.isEmpty ? "Send email" : "Send email to \(recipientFirst)",
                        systemImage: "envelope.fill",
                        compact: true,
                        disabled: busy || !canDirectSendEmail || isBlocked
                    ) {
                        onDirectSendEmailStep()
                    }
                    .help(blockedReason ?? "")
                } else if isDirectSendSlack {
                    V2SecondaryButton(
                        title: "Send in Slack",
                        systemImage: "bubble.left.fill",
                        compact: true,
                        disabled: busy || isBlocked
                    ) {
                        onDirectSendSlackStep?()
                    }
                    .help(blockedReason ?? "Send directly from your connected Slack account")
                } else if step.type == .markDone {
                    V2SecondaryButton(
                        title: "Mark as done",
                        systemImage: "checkmark.circle.fill",
                        compact: true,
                        disabled: busy || isBlocked
                    ) {
                        onMarkDoneStep()
                    }
                    .help(blockedReason ?? "")
                } else if step.type == .archive {
                    V2SecondaryButton(
                        title: "Archive",
                        systemImage: "archivebox.fill",
                        compact: true,
                        disabled: busy || isBlocked
                    ) {
                        onArchiveStep?()
                    }
                    .help(blockedReason ?? "")
                } else {
                    V2SecondaryButton(
                        title: "Approve this step",
                        compact: true,
                        disabled: busy || isBlocked
                    ) {
                        onApproveStep(step)
                    }
                    .help(blockedReason ?? "")
                }
            }
        }
        .padding(10)
        .background(
            (highlightedStepIndex == step.index ? V2Theme.revisionOrange.opacity(0.10) : V2Theme.surfaceSubtle),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    highlightedStepIndex == step.index ? V2Theme.revisionOrange : V2Theme.borderSubtle,
                    lineWidth: highlightedStepIndex == step.index ? 1.5 : 1
                )
        )
        .id("v2-step-\(step.index)")
    }

    @ViewBuilder
    private func liveStatusChip(
        step: V2ActionStep,
        liveUpdate: V2LiveStepUpdate?,
        fallbackTint: Color
    ) -> some View {
        if let liveUpdate {
            let chipColor = liveUpdate.status.tint
            let statusLabel = liveUpdate.status.displayLabel(agentName: agentName)
            let text: String = {
                if let note = liveUpdate.note {
                    let cleanNote = V2PlainText.humanize(note, agentName: agentName)
                    if !cleanNote.isEmpty {
                        return "\(statusLabel) · \(cleanNote)"
                    }
                }
                return statusLabel
            }()
            HStack(spacing: 4) {
                if liveUpdate.status == .agentWorking {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }
                Text(text)
                    .font(V2Theme.micro)
                    .lineLimit(1)
            }
            .foregroundStyle(chipColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(chipColor.opacity(0.24), lineWidth: 1))
        } else if step.state == .approved {
            let timeSuffix: String = {
                if let t = liveStatus.latestDispatch?.time, !t.isEmpty {
                    return " (\(t))"
                }
                if let approvedAt {
                    return " (\(V2ConnectionsHelper.localShortTime(approvedAt)))"
                }
                return ""
            }()
            HStack(spacing: 4) {
                Text("⏳ Waiting for an agent\(timeSuffix)")
                    .font(V2Theme.micro)
                    .lineLimit(1)
            }
            .foregroundStyle(V2Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(V2Theme.textSecondary.opacity(0.22), lineWidth: 1))
        } else {
            V2Chip(
                text: step.state.label,
                color: fallbackTint,
                background: fallbackTint.opacity(0.11),
                border: fallbackTint.opacity(0.24)
            )
        }
    }
}

// MARK: - Ambiguous Channel Banner

struct V2AmbiguousChannelBanner: View {
    let onTreatAsSlack: () -> Void
    let onTreatAsEmail: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(V2Theme.revisionOrange)

            Text("❓ Should this go by Slack or email?")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                V2SecondaryButton(title: "💬 Use Slack", compact: true) {
                    onTreatAsSlack()
                }
                V2SecondaryButton(title: "✉️ Use email", compact: true) {
                    onTreatAsEmail()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
    }
}

// MARK: - Decision Answer Card

struct V2DecisionAnswerCard: View {
    let question: String
    let agentName: String
    let busy: Bool
    let hasNotionPage: Bool
    @Binding var answerText: String
    let onSendAnswer: (String) -> Void

    @State private var answerFocused = false
    @State private var answerFocusNonce = 0

    var body: some View {
        let trimmed = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSubmit = !busy && hasNotionPage && !trimmed.isEmpty

        let friendlyAgent = V2PlainText.friendlyAgentName(agentName)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("❓ Needs your answer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            Text(V2PlainText.humanize(question, agentName: friendlyAgent))
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topLeading) {
                V2MultilineComposer(
                    text: $answerText,
                    isFocused: $answerFocused,
                    focusNonce: answerFocusNonce,
                    isEnabled: !busy && hasNotionPage,
                    allowAutoFocus: false,
                    onSubmit: {
                        if canSubmit {
                            onSendAnswer(trimmed)
                        }
                    }
                )
                .frame(minHeight: 30, maxHeight: 88)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)

                if answerText.isEmpty && !answerFocused {
                    Text("Write your reply for \(friendlyAgent)…  (Enter to send)")
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
            }
            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(answerFocused ? V2Theme.focusBlue.opacity(0.8) : V2Theme.borderStrong, lineWidth: answerFocused ? 1.25 : 1))

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: busy ? "Sending…" : "Send reply to \(friendlyAgent)",
                    systemImage: "arrow.up.circle.fill",
                    disabled: !canSubmit
                ) {
                    onSendAnswer(trimmed)
                }
                if !hasNotionPage {
                    Text("Sync with Notion to reply here")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textTertiary)
                }
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
    }
}

// MARK: - Stage Banners (Agent Working / Ready for Final Review / Waiting / Done Summary)

struct V2StageBanner: View {
    let stage: V2TaskActionStage
    let agentName: String
    let holdUntil: String?
    let hasFollowUpDraft: Bool
    var liveStatus: V2LiveCardStatus = .empty
    var approvedAt: Date? = nil
    var steps: [V2ActionStep] = []
    var busy: Bool = false
    var optimisticQueued: Bool = false
    var compact: Bool = false
    var onRetryHandoff: (() -> Void)? = nil

    static func hasVisibleContent(stage: V2TaskActionStage, holdUntil: String?) -> Bool {
        switch stage {
        case .approvedWorking, .readyForFinalReview, .waitingOnOthers:
            return true
        case .needsReview:
            return !(holdUntil?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        case .done:
            return false
        }
    }

    var body: some View {
        switch stage {
        case .approvedWorking:
            agentWorkingPanel

        case .readyForFinalReview:
            HStack(spacing: 8) {
                Text("✅ Ready for your final look")
                    .font(.system(size: compact ? 12 : 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.doneGreen)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(V2Theme.doneGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.doneGreen.opacity(0.30), lineWidth: 1))

        case .waitingOnOthers:
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("⏳ Waiting on a reply")
                        .font(.system(size: compact ? 12 : 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text(hasFollowUpDraft
                        ? (compact
                            ? "A follow-up draft is ready on the left whenever you want to nudge."
                            : "A follow-up draft is ready below whenever you want to nudge.")
                        : "Nothing needed from you right now.")
                        .font(compact ? V2Theme.micro : V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(V2Theme.statusColor(.waiting).opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.statusColor(.waiting).opacity(0.30), lineWidth: 1))

        case .needsReview:
            if let holdUntil, !holdUntil.isEmpty {
                HStack(spacing: 8) {
                    V2Chip(
                        text: "⏳ On hold until \(V2PlainText.humanize(holdUntil))",
                        color: V2Theme.statusColor(.scheduled),
                        background: V2Theme.statusColor(.scheduled).opacity(0.13),
                        border: V2Theme.statusColor(.scheduled).opacity(0.30)
                    )
                    Spacer()
                }
            }

        case .done:
            EmptyView()
        }
    }

    @ViewBuilder
    private var agentWorkingPanel: some View {
        let workState = optimisticQueued
            ? V2AgentWorkState.queued(queuedTimeLabel: V2ConnectionsHelper.localShortTime(Date()))
            : liveStatus.workState(approvedAt: approvedAt)
        let sortedStatuses = liveStatus.stepStatuses.sorted { $0.key < $1.key }
        let approvedSteps = steps.filter { !$0.isProposal }

        let isAmber: Bool = {
            switch workState {
            case .stalled, .notPickedUpYet: return true
            case .working, .queued: return false
            }
        }()
        let friendlyAgent = V2PlainText.friendlyAgentName(agentName)
        let borderTint = isAmber ? V2Theme.revisionOrange : V2Theme.focusBlue

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                switch workState {
                case let .stalled(queuedTime):
                    Text("⚠️ Not started yet — \(friendlyAgent) hasn’t started (asked at \(queuedTime))")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                case .notPickedUpYet:
                    Text("⏳ Waiting for \(friendlyAgent) to start")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                case .working:
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                    Text("🤖 \(friendlyAgent) is on it")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                case let .queued(queuedTime):
                    Text("⏳ Waiting for \(friendlyAgent)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    V2Chip(
                        text: queuedTime.map { "⏳ Waiting since \($0)" } ?? "⏳ Waiting for an agent",
                        color: V2Theme.focusBlue,
                        background: V2Theme.focusBlue.opacity(0.12),
                        border: V2Theme.focusBlue.opacity(0.28)
                    )
                }

                Spacer(minLength: 8)

                if let onRetryHandoff, isAmber {
                    V2PrimaryButton(
                        title: busy ? "Asking again…" : "Ask again",
                        systemImage: "arrow.clockwise",
                        disabled: busy
                    ) {
                        onRetryHandoff()
                    }
                    .help("Send this request to \(friendlyAgent) again")
                }
            }

            if let dispatch = liveStatus.latestDispatch {
                HStack(spacing: 6) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                    Text("Sent to \(V2PlainText.friendlyAgentName(dispatch.agent)) at \(dispatch.time)")
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }
            }

            if !sortedStatuses.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sortedStatuses, id: \.key) { stepIdx, update in
                        HStack(alignment: .center, spacing: 6) {
                            Text("Step \(stepIdx):")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(V2Theme.textSecondary)
                            V2Chip(
                                text: update.status.displayLabel(agentName: friendlyAgent),
                                color: update.status.tint,
                                background: update.status.tint.opacity(0.12),
                                border: update.status.tint.opacity(0.26)
                            )
                            if let note = update.note {
                                let cleanNote = V2PlainText.humanize(note, agentName: friendlyAgent)
                                if !cleanNote.isEmpty {
                                    Text(cleanNote)
                                        .font(V2Theme.meta)
                                        .foregroundStyle(V2Theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if let eta = update.eta {
                                let cleanETA = V2PlainText.humanize(eta)
                                if !cleanETA.isEmpty {
                                    V2Chip(
                                        text: "About \(cleanETA)",
                                        color: V2Theme.focusBlue,
                                        background: V2Theme.focusBlue.opacity(0.10),
                                        border: V2Theme.focusBlue.opacity(0.24),
                                        systemImage: "timer"
                                    )
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else if !approvedSteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Approved steps:")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                    ForEach(approvedSteps.prefix(4)) { step in
                        HStack(spacing: 6) {
                            Image(systemName: step.type.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2TypedStepsCard.tint(for: step.type))
                            Text("\(step.index). \(V2PlainText.humanize(step.title, agentName: friendlyAgent))")
                                .font(V2Theme.meta)
                                .foregroundStyle(V2Theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(borderTint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(borderTint.opacity(0.32), lineWidth: 1))
    }
}

// MARK: - Flags / Issues Box

struct V2FlagsIssuesBox: View {
    let flags: [V2CardFlag]
    let onJumpToStep: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("⚠️ Needs attention")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(flags) { flag in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(V2Theme.revisionOrange)
                        Text(V2PlainText.humanize(flag.text))
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        if let stepIndex = flag.fixStepIndex {
                            Button("See step \(stepIndex)") {
                                onJumpToStep(stepIndex)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.revisionOrange)
                            .underline()
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.revisionOrange.opacity(0.34), lineWidth: 1))
    }
}

// MARK: - Proactive Ideas from Agent ("Proposal:" steps)

struct V2ProposalIdeasCard: View {
    let proposals: [V2ActionStep]
    let agentName: String
    let busy: Bool
    var liveStatus: V2LiveCardStatus = .empty
    var compact: Bool = false
    @Binding var skippedIDs: Set<String>
    let onApproveProposal: (V2ActionStep) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(V2Theme.focusBlue)
                Text("IDEAS FROM \(V2PlainText.friendlyAgentName(agentName).uppercased())")
                    .font(V2Theme.sectionHeader)
                    .tracking(0.6)
                    .foregroundStyle(V2Theme.textTertiary)
                Text("\(proposals.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(V2Theme.pillTrackBackground, in: Capsule())
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(proposals) { step in
                    let isSkipped = skippedIDs.contains(step.id)
                    let liveUpdate = liveStatus.update(forStep: step.index, cardIDs: step.dependsOnCardIDs)
                    let isDone = step.state == .done || liveUpdate?.status == .done

                    VStack(alignment: .leading, spacing: compact ? 8 : 0) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(isSkipped ? V2Theme.textTertiary : V2Theme.focusBlue)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(V2PlainText.humanize(step.title, agentName: agentName))
                                    .font(.system(size: compact ? 12.5 : 13, weight: .medium))
                                    .foregroundStyle(isSkipped ? V2Theme.textTertiary : V2Theme.textPrimary)
                                    .strikethrough(isSkipped, color: V2Theme.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !step.detail.isEmpty {
                                    Text(V2PlainText.humanize(step.detail, agentName: agentName))
                                        .font(compact ? V2Theme.micro : V2Theme.meta)
                                        .foregroundStyle(V2Theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let liveUpdate {
                                    let statusLabel = liveUpdate.status.displayLabel(agentName: agentName)
                                    let chipText: String = {
                                        if let note = liveUpdate.note {
                                            let cleanNote = V2PlainText.humanize(note, agentName: agentName)
                                            if !cleanNote.isEmpty { return "\(statusLabel) · \(cleanNote)" }
                                        }
                                        return statusLabel
                                    }()
                                    V2Chip(
                                        text: chipText,
                                        color: liveUpdate.status.tint,
                                        background: liveUpdate.status.tint.opacity(0.11),
                                        border: liveUpdate.status.tint.opacity(0.24)
                                    )
                                }
                            }

                            if !compact {
                                Spacer(minLength: 8)
                                proposalButtons(step: step, isSkipped: isSkipped, isDone: isDone)
                            }
                        }

                        if compact && (isSkipped || !isDone) {
                            HStack(spacing: 6) {
                                proposalButtons(step: step, isSkipped: isSkipped, isDone: isDone)
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, 22)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.focusBlue.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.focusBlue.opacity(0.22), lineWidth: 1))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
        }
    }

    @ViewBuilder
    private func proposalButtons(step: V2ActionStep, isSkipped: Bool, isDone: Bool) -> some View {
        if isSkipped {
            V2GhostButton(title: "Undo", compact: true) {
                skippedIDs.remove(step.id)
            }
        } else if !isDone {
            HStack(spacing: 6) {
                V2SecondaryButton(
                    title: "Approve",
                    systemImage: "checkmark",
                    compact: true,
                    disabled: busy
                ) {
                    onApproveProposal(step)
                }
                .help("Approve just this idea")

                V2GhostButton(title: "Skip", compact: true) {
                    skippedIDs.insert(step.id)
                }
            }
        }
    }
}

struct V2DoneSummaryCard: View {
    let item: TodoItem
    let receipt: EmailDraftReceipt?
    let gmailURL: URL?
    let steps: [V2ActionStep]
    let feedbackPill: V2FeedbackPillState?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("✅ Completed")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                if let receipt {
                    V2Chip(
                        text: V2DirectSendController.localSentLabel(receipt.at),
                        color: V2Theme.doneGreen,
                        background: V2Theme.doneGreen.opacity(0.13),
                        border: V2Theme.doneGreen.opacity(0.30),
                        systemImage: "envelope.fill"
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                if let receipt {
                    summaryRow("To", value: receipt.to.joined(separator: ", "))
                    if !receipt.subject.isEmpty {
                        summaryRow("Subject", value: receipt.subject)
                    }
                    summaryRow("Sent", value: V2DirectSendController.localSentLabel(receipt.at))
                } else if !steps.isEmpty {
                    ForEach(steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.doneGreen)
                            Text(V2PlainText.humanize(step.title))
                                .font(V2Theme.bodyRegular)
                                .foregroundStyle(V2Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if let action = item.proposedAction, !action.isEmpty {
                    Text(V2PlainText.humanize(TaskDetailText.sanitize(action)))
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let gmailURL {
                    HStack {
                        V2LinkPill(
                            url: gmailURL,
                            label: "Open thread in Gmail",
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
                .padding(.vertical, 10)
                .background(V2Theme.surfaceSubtle)
            }
        }
        .background(V2Theme.surface, in: V2Theme.cardShape)
        .overlay(V2Theme.cardShape.strokeBorder(V2Theme.doneGreen.opacity(0.32), lineWidth: 1))
    }

    private func summaryRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(V2Theme.meta)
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

// MARK: - Agent Question Card & Confirmation Sheet

struct V2AgentQuestionCard: View {
    let question: V2AgentQuestion
    let agentName: String
    let answeredText: String?
    var deliveryState: V2DecisionOutbox.DeliveryStatus? = nil
    let busy: Bool
    let onSelectOption: (V2AgentQuestion, V2AgentQuestionOption) -> Void

    @State private var expandedWhenAnswered = false

    private var deliveryPill: (text: String, color: Color) {
        switch deliveryState {
        case .sending, .retrying:
            return ("Sending…", V2Theme.revisionOrange)
        case .failed:
            return ("⚠️ Retrying…", V2Theme.revisionOrange)
        case .delivered, .none:
            return ("Delivered ✅", V2Theme.doneGreen)
        }
    }

    var body: some View {
        let displayAgent = V2PlainText.friendlyAgentName(question.agentName ?? agentName)

        if let answeredText {
            let pill = deliveryPill
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(V2Theme.snappy) {
                        expandedWhenAnswered.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("Answered: \(V2PlainText.humanize(answeredText))")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)
                        V2Chip(
                            text: pill.text,
                            color: pill.color,
                            background: pill.color.opacity(0.12),
                            border: pill.color.opacity(0.28)
                        )
                        Spacer()
                        Image(systemName: expandedWhenAnswered ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expandedWhenAnswered {
                    Text(V2PlainText.humanize(question.question, agentName: displayAgent))
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("❓ Question from \(displayAgent)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer()
                    if let ts = question.timestampLabel, !ts.isEmpty {
                        Text(ts)
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                }

                Text(V2PlainText.humanize(question.question, agentName: displayAgent))
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !question.options.isEmpty {
                    let firstPrimaryID = question.options.first(where: { !$0.isDanger })?.id
                    V2FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(question.options) { option in
                            let cleanLabel = V2PlainText.humanize(option.label)
                            if option.isDanger {
                                Button {
                                    onSelectOption(question, option)
                                } label: {
                                    Text(cleanLabel)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.dangerRed)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(V2Theme.dangerRed.opacity(0.55), lineWidth: 1.2)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(busy)
                            } else if option.id == firstPrimaryID {
                                V2PrimaryButton(
                                    title: cleanLabel,
                                    disabled: busy
                                ) {
                                    onSelectOption(question, option)
                                }
                            } else {
                                V2SecondaryButton(
                                    title: cleanLabel,
                                    disabled: busy
                                ) {
                                    onSelectOption(question, option)
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surfaceRaised, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.revisionOrange.opacity(0.36), lineWidth: 1.2))
        }
    }
}

struct V2AgentQuestionConfirmPending: Identifiable {
    let id = UUID()
    let question: V2AgentQuestion
    let option: V2AgentQuestionOption
}

struct V2AgentQuestionConfirmSheet: View {
    let pending: V2AgentQuestionConfirmPending
    let agentName: String
    let submitting: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let displayAgent = V2PlainText.friendlyAgentName(pending.question.agentName ?? agentName)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: pending.option.isDanger ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pending.option.isDanger ? V2Theme.dangerRed : V2Theme.revisionOrange)
                Text("Confirm your reply")
                    .font(V2Theme.titleLarge)
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            Text("Reply: \(V2PlainText.humanize(pending.option.label)). \(displayAgent) will continue from here.")
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer()
                V2SecondaryButton(title: "Cancel", disabled: submitting) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                if pending.option.isDanger {
                    Button {
                        onConfirm()
                    } label: {
                        Text(submitting ? "Sending..." : "Confirm")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(V2Theme.dangerRed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(submitting)
                } else {
                    V2PrimaryButton(
                        title: submitting ? "Sending..." : "Confirm",
                        disabled: submitting
                    ) {
                        onConfirm()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(V2Theme.sidebarBackground)
    }
}

// MARK: - Slack Direct Send Confirmation Sheet & Receipt

struct V2SlackSendPending: Identifiable {
    let id = UUID()
    let draft: V2EditableSlackDraft
    let workspace: V2SlackWorkspaceRecord
    var targetItem: TodoItem? = nil
    var isSideDraft: Bool = false
    var inlineEntryID: String? = nil
}

struct V2SlackSendConfirmationSheet: View {
    let pending: V2SlackSendPending
    let sending: Bool
    let errorMessage: String?
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let dest = pending.draft.displayHeader.isEmpty ? pending.draft.channel : pending.draft.displayHeader
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                V2SourceIconView(.slack, size: 16)
                Text("💬 Send Slack message")
                    .font(V2Theme.titleLarge)
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                metaRow("Workspace", pending.workspace.teamName)
                metaRow("Destination", dest.isEmpty ? "Slack conversation" : dest)
                if let note = pending.draft.threadNote, !note.isEmpty {
                    metaRow("Thread", "Reply in thread (\(V2PlainText.humanize(note)))")
                } else if let ts = pending.draft.threadTS, !ts.isEmpty {
                    metaRow("Thread", "Reply in thread")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            ScrollView(.vertical, showsIndicators: true) {
                Text(pending.draft.cleanBody.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(minHeight: 80, maxHeight: 220)
            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(V2Theme.focusBlue)
                Text(
                    pending.isSideDraft
                        ? "Sends from your account in \(pending.workspace.teamName) (keeps this task open)"
                        : "Sends from your account in \(pending.workspace.teamName)"
                )
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(V2PlainText.humanize(errorMessage))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                V2SecondaryButton(title: "Cancel", disabled: sending) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                V2PrimaryButton(
                    title: sending ? "Sending..." : "Send Slack message",
                    systemImage: "bubble.left.fill",
                    disabled: sending || errorMessage != nil
                ) {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(V2Theme.sidebarBackground)
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textTertiary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct V2SlackReceiptCard: View {
    let receipt: V2SlackSentReceipt

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(V2Theme.doneGreen)
            VStack(alignment: .leading, spacing: 2) {
                Text("✅ Sent to \(receipt.destination) in \(receipt.teamName)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("Sent \(V2ConnectionsHelper.localDateTime(receipt.sentAt))")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
            }
            Spacer()
            if let permalink = receipt.permalink,
               V2DraftParser.isSlackURL(permalink),
               let url = URL(string: permalink) {
                V2GhostButton(title: "Open in Slack", systemImage: "arrow.up.right.square", compact: true) {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .padding(12)
        .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.doneGreen.opacity(0.28), lineWidth: 1))
    }
}
#endif
