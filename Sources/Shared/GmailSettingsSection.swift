import SwiftUI

@MainActor
package struct GmailSettingsSection: View {
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var account: String?
    @AppStorage(GmailSender.fromKey, store: GmailSender.preferences) private var selection: String?
    @State private var aliases: [GmailAlias]?
    @State private var busy = false
    @State private var errorMessage: String?
    private let sender = GmailSender.shared

    package init() {}

    package var body: some View {
        Section("Email sending") {
            if let account {
                LabeledContent("Gmail account", value: account)
                if let aliases, let from = GmailIdentity.from(aliases: aliases, selected: selection) {
                    Picker("From", selection: Binding(get: { from }, set: { selection = $0 })) {
                        ForEach(GmailIdentity.choices(aliases), id: \.self) { Text($0).tag($0) }
                    }
                } else if aliases != nil {
                    Text(GmailSendingError.missingAlias.localizedDescription).foregroundStyle(.secondary)
                }
                Button("Refresh From addresses") { perform { try await sender.aliases() } }
                Button("Disconnect") {
                    do {
                        try sender.disconnect()
                        aliases = nil
                        errorMessage = nil
                    } catch { errorMessage = error.localizedDescription }
                }
            } else {
                Button("Connect Gmail") { perform { try await sender.connect() } }
            }
            if busy { ProgressView().controlSize(.small) }
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .onAppear {
            if account != nil { perform { try await sender.aliases() } }
        }
    }

    private func perform(_ operation: @escaping () async throws -> [GmailAlias]) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do { aliases = try await operation() }
            catch { errorMessage = error.localizedDescription }
        }
    }
}
