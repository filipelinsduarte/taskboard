#if os(macOS)
import AppKit
import SwiftUI

@MainActor
struct SlackDraftCard: View {
    @State private var draft: SlackDraft
    @State private var copied = false
    @State private var openFailed = false
    private let sourceURL: URL?
    private let sender = SlackSender()
    let approve: ((String?) -> Void)?

    init(draft: SlackDraft, sourceURL: URL?, approve: ((String?) -> Void)?) {
        var initial = draft
        if initial.workspace.isEmpty, let host = sourceURL?.host,
           host != "slack.com", host != "app.slack.com", sourceURL?.scheme == "https" {
            initial.workspace = String(host.dropLast(".slack.com".count))
        }
        _draft = State(initialValue: initial)
        self.sourceURL = sourceURL
        self.approve = approve
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: DesignSystem.unit) {
                LabeledContent("Workspace") {
                    TextField("Workspace", text: $draft.workspace, prompt: Text("Workspace name")).labelsHidden()
                }
                LabeledContent("Channel or person") {
                    TextField("Channel or person", text: $draft.destination, prompt: Text("#channel or name")).labelsHidden()
                }
                DraftBodyEditor(text: $draft.body, label: "Slack message")
                HStack {
                    HStack {
                        Button("Send") {}
                            .buttonStyle(.borderedProminent)
                            .disabled(!sender.canSend)
                    }
                    .help(SlackSender.unavailableMessage)
                    Button(copied ? "Copied" : "Copy", action: copy).buttonStyle(.bordered)
                    Button("Open in Slack", action: openSlack).buttonStyle(.bordered)
                }
                if let approve {
                    Button("Approve") { approve(nil) }.buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SourceLabel(origin: .slack, title: "Slack draft")
        }
        .onChange(of: draft.body) { copied = false }
        .alert("Slack could not be opened", isPresented: $openFailed) { Button("OK") {} }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(draft.body, forType: .string)
    }

    private func openSlack() {
        guard let url = sourceURL ?? URL(string: "slack://open") else { return }
        openFailed = !NSWorkspace.shared.open(url)
    }
}
#endif
