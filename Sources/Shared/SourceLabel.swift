#if os(macOS)
import SwiftUI

package struct SourceLabel: View {
    private let icon: SourceIcon
    private let title: String

    package init(origin: TaskOrigin, title: String? = nil, gmailBacked: Bool = false) {
        icon = SourceIcon(origin: origin, gmailBacked: gmailBacked)
        self.title = title ?? origin.label
    }

    package init(item: TodoItem, title: String? = nil) {
        icon = SourceIcon(item: item)
        self.title = title ?? item.displayOrigin.label
    }

    package var body: some View {
        HStack(spacing: DesignSystem.compact) {
            SourceIconView(icon)
            Text(title).lineLimit(1)
        }
    }
}
#endif
