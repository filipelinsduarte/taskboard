#if os(macOS)
import AppKit
import SwiftUI

@MainActor
package struct TaskActionView: View {
    let item: TodoItem
    let notionURL: URL?
    let approve: ((String?) -> Void)?
    let requestDraft: (() -> Bool)?
    let done: (() -> Void)?
    let focus: (() -> Void)?
    let openBoard: (() -> Void)?
    let openEmailSettings: (() -> Void)?
    @State private var requested = false
    @State private var actionFailed = false

    package init(item: TodoItem, notionURL: URL?, approve: ((String?) -> Void)? = nil,
                 requestDraft: (() -> Bool)? = nil, done: (() -> Void)? = nil, focus: (() -> Void)? = nil,
                 openBoard: (() -> Void)? = nil, openEmailSettings: (() -> Void)? = nil) {
        self.item = item
        self.notionURL = notionURL
        self.approve = approve
        self.requestDraft = requestDraft
        self.done = done
        self.focus = focus
        self.openBoard = openBoard
        self.openEmailSettings = openEmailSettings
    }

    package var body: some View {
        let action = item.structuredAction
        let actionTitle = action?.slack != nil && action?.action.isEmpty == true ? item.title : action?.preview
        let headline = TaskDetailText.links(in: actionTitle ?? item.title)
        ActionColumns {
            VStack(alignment: .leading, spacing: 12) {
                Text("Action").font(.headline).accessibilityAddTraits(.isHeader)
                let title = headline.text.isEmpty ? item.title : headline.text
                Text(title).font(.headline).lineLimit(1).help(title)
                draft(action)
                if item.isApproved { Text("Approved").font(.caption).foregroundStyle(.secondary) }
                if done != nil || focus != nil {
                    HStack {
                        if let done { Button("Done", action: done).buttonStyle(.bordered) }
                        if let focus { Button("Focus session", action: focus).buttonStyle(.borderedProminent) }
                    }
                }
                if let action, !action.steps.isEmpty { TaskNextSteps(steps: action.steps) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 16) {
                if let action, !action.take.isEmpty { TaskAgentTake(points: action.take) }
                ForEach(links(for: action, headline: headline.urls), id: \.self) { TaskLinkPill(url: $0) }
                if let notionURL { Link("Open in Notion", destination: notionURL).buttonStyle(.bordered) }
                if let openBoard { Button("Open in TaskBoard", action: openBoard).buttonStyle(.link) }
                TaskActionHistory(entries: action?.history ?? [], item: item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Action could not be completed", isPresented: $actionFailed) { Button("OK") {} }
    }

    @ViewBuilder
    private func draft(_ action: ProposedAction?) -> some View {
        if let slack = action?.slack {
            let source = SlackDraft.sourceLink(item.urlString) ?? SlackDraft.sourceLink(action?.action)
                ?? TaskDetailText.links(in: action?.action ?? "").urls.first(where: SlackDraft.isSlackHost)
            SlackDraftCard(draft: slack, sourceURL: source, approve: approve)
        } else if let email = action?.email {
            EmailDraftCard(original: email, item: item, approve: approve) {
                if let openEmailSettings {
                    Button("Connect Gmail to send", action: openEmailSettings)
                } else {
                    SettingsLink { Text("Connect Gmail to send") }
                }
            }
        } else if let approve, action != nil {
            Button("Approve") { approve(nil) }.buttonStyle(.borderedProminent)
        } else if action == nil {
            Text("No draft yet").foregroundStyle(.secondary)
            if let requestDraft {
                Button(requested ? "Draft requested" : "Ask agent to draft") {
                    requested = requestDraft()
                    actionFailed = !requested
                }
                .buttonStyle(.borderedProminent)
                .disabled(requested)
            }
        }
    }

    private func links(for action: ProposedAction?, headline: [URL]) -> [URL] {
        var urls = headline
        urls += action?.take.flatMap { TaskDetailText.links(in: $0).urls } ?? []
        if let url = item.url, url != notionURL { urls.append(url) }
        var seen: Set<URL> = []
        return urls.filter { $0 != notionURL && seen.insert($0).inserted }
    }
}

private struct ActionColumns: Layout {
    var gap: CGFloat { 24 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + gap
        let columns = columnWidths(total: width)
        let left = subviews[0].sizeThatFits(.init(width: columns.left, height: nil))
        let right = subviews[1].sizeThatFits(.init(width: columns.right, height: nil))
        return CGSize(width: width, height: max(left.height, right.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnWidths(total: bounds.width)
        subviews[0].place(at: bounds.origin, proposal: .init(width: columns.left, height: nil))
        let right = CGPoint(x: bounds.minX + columns.left + gap, y: bounds.minY)
        subviews[1].place(at: right, proposal: .init(width: columns.right, height: nil))
    }

    private func columnWidths(total: CGFloat) -> (left: CGFloat, right: CGFloat) {
        let available = max(0, total - gap)
        let left = available * 0.60
        return (left, available - left)
    }
}
#endif
