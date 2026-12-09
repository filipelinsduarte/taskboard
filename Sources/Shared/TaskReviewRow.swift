#if os(macOS)
import SwiftUI

package struct TaskReviewRow: View {
    let item: TodoItem
    let approve: (() -> Bool)?
    let requestDraft: (() -> Bool)?
    private let nativeStyle: Bool
    @State private var requested = false
    @State private var failed = false

    package init(item: TodoItem, approve: (() -> Bool)?, requestDraft: (() -> Bool)?, nativeStyle: Bool = false) {
        self.item = item
        self.approve = approve
        self.requestDraft = requestDraft
        self.nativeStyle = nativeStyle
    }

    package var body: some View {
        if item.canReview {
            Group {
                if item.structuredAction != nil, !item.isApproved, let approve {
                    button("Approve", perform: approve)
                } else if item.structuredAction == nil, let requestDraft {
                    button(requested ? "Draft requested" : "Ask agent to draft") {
                        requested = requestDraft()
                        return requested
                    }
                    .disabled(requested)
                }
            }
            .alert("Task update could not be saved", isPresented: $failed) { Button("OK") {} }
        }
    }

    @ViewBuilder
    private func button(_ label: String, perform: @escaping () -> Bool) -> some View {
        if nativeStyle {
            Button(label) { failed = !perform() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else {
            Button { failed = !perform() } label: { Text(label).glassCapsule() }
                .buttonStyle(.plain)
        }
    }
}
#endif
