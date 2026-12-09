import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry package var emailDraftSnapshot = false
    @Entry package var draftBodyMaximumHeight: CGFloat = 270
}

@MainActor
struct EmailDraftCard<Settings: View>: View {
    let item: TodoItem
    let agentDraft: EmailDraft
    let approve: ((String?) -> Void)?
    @ViewBuilder let settings: () -> Settings

    @Environment(\.emailDraftSnapshot) private var snapshot
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var account: String?
    @State private var original: EmailDraft
    @State private var draft: EmailDraft
    @State private var saved: EmailDraftState?
    @State private var showBcc: Bool
    @State private var reply: GmailReply?
    @State private var aliases: [String] = []
    @State private var loadAttempt = 0
    @State private var loading = false
    @State private var senderError: String?
    @State private var saveError: String?
    @State private var errorMessage: String?
    @State private var confirmation: Confirmation?
    @State private var preparing = false
    @State private var sending = false
    @State private var copied = false
    @State private var pendingSave: Task<Void, Never>?

    init(original: EmailDraft, item: TodoItem, approve: ((String?) -> Void)?,
         @ViewBuilder settings: @escaping () -> Settings) {
        self.item = item
        self.agentDraft = original
        self.approve = approve
        self.settings = settings
        let state = item.emailDraftState
        let draft = state?.draft ?? original
        _original = State(initialValue: original)
        _draft = State(initialValue: draft)
        _saved = State(initialValue: state)
        _showBcc = State(initialValue: !draft.bcc.isEmpty)
    }

    var body: some View {
        Group {
            if saved?.dismissed != true {
                GroupBox {
                    if let receipt = saved?.receipt { sentReceipt(receipt) }
                    else { form }
                } label: {
                    HStack {
                        SourceLabel(origin: .email, title: "Email draft", gmailBacked: item.isGmailBacked)
                        Spacer()
                        Text(status).font(.caption.weight(.medium))
                            .padding(.horizontal, DesignSystem.compact)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
        .task(id: GmailLoad(account: account, attempt: loadAttempt)) { await loadGmail() }
        .onDisappear { flush() }
        .sheet(item: $confirmation) { review in
            confirmationSheet(review).interactiveDismissDisabled(sending)
        }
    }

    private var status: String {
        if let at = saved?.receipt?.at {
            var format = Date.FormatStyle()
            format.timeZone = TimeZone(identifier: "UTC") ?? .current
            return "Sent " + at.formatted(format.hour().minute())
        }
        return draft == original ? "Draft" : "Edited"
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: DesignSystem.unit) {
            VStack(alignment: .leading, spacing: DesignSystem.compact) {
                row("From") {
                    Picker("From", selection: fromSelection) {
                        if selectedAlias == nil {
                            Text(aliases.isEmpty ? draft.from : "Choose a verified alias").tag("").disabled(!aliases.isEmpty)
                        }
                        ForEach(aliases, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .disabled(aliases.isEmpty)
                }
                row("To") { EmailRecipientField(label: "To", text: field(\.toField)) }
                row("Cc") { EmailRecipientField(label: "Cc", text: field(\.ccField)) }
                if showBcc {
                    row("Bcc") { EmailRecipientField(label: "Bcc", text: field(\.bcc)) }
                } else {
                    Button("Add Bcc") { showBcc = true }.buttonStyle(.link)
                }
                row("Subject") { TextField("Subject", text: field(\.subject)).labelsHidden() }
                Divider()
                DraftBodyEditor(text: field(\.body), label: "Email body")
            }
            .disabled(preparing || sending || (loading && item.gmailDraftLink != nil))
            footer
            if let senderError {
                HStack {
                    Text(senderError).font(.callout).foregroundStyle(.red)
                    Button("Retry Gmail") { loadAttempt += 1 }.buttonStyle(.link)
                }
            }
            if let saveError { Text(saveError).font(.callout).foregroundStyle(.red) }
            if confirmation == nil, let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: DesignSystem.compact) {
            HStack {
                Button("Send", action: prepare)
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!canSend)
                Button(copied ? "Copied" : "Copy", action: copy).buttonStyle(.bordered)
                Button("Open in Gmail", action: openGmail)
                    .buttonStyle(.bordered)
                    .disabled(draft.composeURL == nil)
            }
            .disabled(preparing || sending)
            if let approve {
                Button("Approve & send for review") {
                    guard flush() else { return }
                    approve(draft.body == original.body ? nil : draft.body)
                }
                .buttonStyle(.borderedProminent)
                .disabled(preparing || sending || draft.body.utf8.count > 8192)
            }
            HStack {
                Button("Reset to agent draft", action: reset)
                    .disabled(draft == original || preparing || sending)
                Button("Discard draft", role: .destructive, action: discard)
                    .disabled(item.storeRevision == nil || preparing || sending)
            }
            .buttonStyle(.link)
            if account == nil && !snapshot { settings().buttonStyle(.bordered) }
            if loading || preparing { ProgressView("Preparing email…").controlSize(.small) }
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignSystem.compact) {
            Text(label).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sentReceipt(_ receipt: EmailDraftReceipt) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.compact) {
            LabeledContent("To", value: receipt.to.joined(separator: ", "))
            if !receipt.cc.isEmpty { LabeledContent("Cc", value: receipt.cc.joined(separator: ", ")) }
            if !receipt.bcc.isEmpty { LabeledContent("Bcc", value: receipt.bcc.joined(separator: ", ")) }
            LabeledContent("Subject", value: receipt.subject)
        }
    }

    private var message: GmailMessage? { try? GmailMessage(draft: draft, from: draft.from) }

    private var selectedAlias: String? {
        aliases.first { $0.caseInsensitiveCompare(draft.from) == .orderedSame }
    }

    private var fromSelection: Binding<String> {
        Binding(get: { selectedAlias ?? "" }, set: { field(\.from).wrappedValue = $0 })
    }

    private var canSend: Bool {
        (snapshot || account != nil) && item.storeRevision != nil && item.canReview
            && selectedAlias != nil && senderError == nil && message != nil
            && !loading && !preparing && !sending && confirmation == nil
    }

    private func field(_ keyPath: WritableKeyPath<EmailDraft, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath] }, set: { value in
            guard draft[keyPath: keyPath] != value else { return }
            draft[keyPath: keyPath] = value
            copied = false
            pendingSave?.cancel()
            pendingSave = Task {
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
                flush()
            }
        })
    }

    @discardableResult
    private func flush() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        guard saved?.receipt == nil, saved?.dismissed != true else { return true }
        return persist(draft == original ? nil : EmailDraftState(draft: draft))
    }

    private func persist(_ state: EmailDraftState?) -> Bool {
        guard saved != state else { return true }
        guard !snapshot, item.storeRevision != nil else { return false }
        do {
            try TaskStore.openLive().saveEmailDraft(item: item, replacing: saved, with: state)
            saved = state
            saveError = nil
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    private func reset() {
        guard persist(nil) else { return }
        pendingSave?.cancel()
        draft = original
        showBcc = !draft.bcc.isEmpty
        copied = false
    }

    private func discard() {
        if persist(EmailDraftState(dismissed: true)) { pendingSave?.cancel() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(draft.clipboardText, forType: .string)
    }

    private func openGmail() {
        if let url = draft.composeURL, !NSWorkspace.shared.open(url) {
            errorMessage = "The email draft could not be opened in Gmail."
        }
    }

    private func loadGmail() async {
        if snapshot { aliases = [GmailIdentity.preferredFrom]; return }
        loading = false
        guard saved?.dismissed != true, saved?.receipt == nil else { return }
        aliases = []
        reply = nil
        senderError = nil
        guard account != nil else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let verified = GmailIdentity.choices(try await GmailSender.shared.aliases())
            try Task.checkCancellation()
            aliases = verified
            if let link = item.gmailDraftLink {
                let metadata = try await GmailSender.shared.draftMetadata(for: link)
                try Task.checkCancellation()
                let baseline = agentDraft.prefilled(from: metadata, ownAddresses: verified + [GmailIdentity.account])
                if draft == original { draft = baseline }
                original = baseline
                reply = metadata.reply
            } else if original.subject.lowercased().hasPrefix("re:") {
                let resolved = try await GmailSender.shared.originalReply(for: original)
                try Task.checkCancellation()
                reply = resolved
            }
            if !verified.contains(where: { $0.caseInsensitiveCompare(GmailIdentity.preferredFrom) == .orderedSame }) {
                senderError = GmailSendingError.missingAlias.localizedDescription
            }
        } catch {
            if !Task.isCancelled { senderError = error.localizedDescription }
        }
    }

    private func prepare() {
        guard canSend, !snapshot, let revision = item.storeRevision, flush() else { return }
        preparing = true
        errorMessage = nil
        var reviewed = item
        reviewed.emailDraftState = saved
        let draft = draft
        let reply = reply
        Task {
            defer { preparing = false }
            do {
                let email = try await GmailSender.shared.prepare(draft, reply: reply)
                confirmation = Confirmation(email: email, revision: revision, item: reviewed)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func confirmationSheet(_ review: Confirmation) -> some View {
        let mail = review.email.message
        return VStack(alignment: .leading, spacing: DesignSystem.unit) {
            Text("Confirm email").font(.headline)
            LabeledContent("From", value: mail.fromHeader)
            LabeledContent("To", value: mail.to.joined(separator: ", "))
            LabeledContent("Cc", value: mail.cc.isEmpty ? "None" : mail.cc.joined(separator: ", "))
            LabeledContent("Bcc", value: mail.bcc.isEmpty ? "None" : mail.bcc.joined(separator: ", "))
            LabeledContent("Subject", value: mail.subject)
            if let reply = review.email.reply {
                LabeledContent("Reply in thread", value: reply.subject)
            } else {
                Text("New email")
            }
            Divider()
            ScrollView {
                Text(mail.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 110, maxHeight: 240)
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            HStack {
                if sending { ProgressView("Sending…").controlSize(.small) }
                Spacer()
                Button(errorMessage == nil ? "Cancel" : "Close") { confirmation = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(sending)
                Button("Send") { send(review) }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending || errorMessage != nil)
            }
        }
        .padding(DesignSystem.inset)
        .frame(width: 520)
    }

    private func send(_ review: Confirmation) {
        guard !sending, errorMessage == nil else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                let delivery = TaskEmailDelivery(sender: GmailSender.shared, store: try TaskStore.openLive())
                let receipt = try await delivery.send(review.email, reviewed: review.item, revision: review.revision)
                saved = EmailDraftState(receipt: receipt)
                confirmation = nil
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private struct GmailLoad: Equatable {
        let account: String?
        let attempt: Int
    }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let email: PreparedEmail
        let revision: Int
        let item: TodoItem
    }
}

struct DraftBodyEditor: View {
    @Environment(\.draftBodyMaximumHeight) private var maximumHeight
    @Binding var text: String
    let label: String
    @State private var height: CGFloat = 100

    var body: some View {
        TextEditor(text: $text)
            .accessibilityLabel(label)
            .frame(height: min(max(height, 100), maximumHeight))
            .background(alignment: .topLeading) {
                Text(text + "\n ")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .font(.system(size: 15))
            .lineSpacing(4)
    }
}
