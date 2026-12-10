import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
package struct GmailSettingsSection: View {
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var account: String?
    @AppStorage(GmailSender.fromKey, store: GmailSender.preferences) private var selection: String?
    @State private var aliases: [GmailAlias]?
    @State private var clientPath: String?
    @State private var busy = false
    @State private var errorMessage: String?
    private let sender = GmailSender.shared

    package init() {}

    package var body: some View {
        Section("Email sending") {
            HStack {
                LabeledContent("OAuth client JSON", value: clientPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Not imported")
                Button(clientPath == nil ? "Import JSON..." : "Change JSON...") {
                    chooseClientJSON()
                }
            }
            if let account {
                LabeledContent("Gmail account", value: account)
                if let aliases, let from = GmailIdentity.from(aliases: aliases, selected: selection) {
                    Picker("From", selection: Binding(get: { from }, set: { selection = $0 })) {
                        ForEach(GmailIdentity.choices(aliases), id: \.self) { Text($0).tag($0) }
                    }
                } else if aliases != nil {
                    Text(GmailSendingError.missingAlias.localizedDescription).foregroundStyle(.secondary)
                }
                Button("Refresh From addresses") { perform { try await sender.aliases(forceRefresh: true) } }
                Button("Disconnect") {
                    do {
                        try sender.disconnect()
                        aliases = nil
                        errorMessage = nil
                    } catch { errorMessage = error.localizedDescription }
                }
            } else {
                Button("Connect Gmail") { perform { try await sender.connect() } }
                    .disabled(clientPath == nil)
                if clientPath == nil {
                    Text("Download a Desktop OAuth client JSON from Google Cloud Console, then click Import JSON above.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if busy { ProgressView().controlSize(.small) }
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .onAppear {
            clientPath = sender.clientSecretPath
            if account != nil { perform { try await sender.aliases() } }
        }
    }

    private func chooseClientJSON() {
        let panel = NSOpenPanel()
        panel.title = "Select Google Desktop OAuth Client JSON"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                clientPath = try sender.importClientSecret(from: url)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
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
