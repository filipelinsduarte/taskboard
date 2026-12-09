import SwiftUI

struct EmailRecipientField: View {
    let label: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @State private var typing = false

    private var parts: [String] { GmailRecipients.tokens(in: text) }
    private var chips: [String] { typing ? Array(parts.dropLast()) : parts }
    private var entry: String { typing ? parts.last ?? "" : "" }

    var body: some View {
        RecipientChipLayout {
            ForEach(Array(chips.enumerated()), id: \.offset) { index, chip in
                chipView(chip, at: index)
            }
            TextField("Add address", text: Binding(get: { entry }, set: update))
                .foregroundStyle(valid(entry) || entry.isEmpty ? Color.primary : Color.red)
                .accessibilityLabel(label)
                .frame(minWidth: 105, idealWidth: 140)
                .focused($focused)
                .onSubmit { typing = false }
        }
        .onChange(of: focused) { _, active in
            if !active { typing = false }
        }
    }

    private func chipView(_ raw: String, at index: Int) -> some View {
        let address = raw.trimmingCharacters(in: .whitespaces)
        let display = address.isEmpty ? "Empty address" : address
        return HStack(spacing: DesignSystem.compact) {
            Button(display) {
                var remaining = parts
                remaining.remove(at: index)
                remaining.append(raw)
                text = remaining.joined(separator: ",")
                typing = true
                focused = true
            }
            .lineLimit(1)
            .help(display)
            Button {
                var remaining = parts
                remaining.remove(at: index)
                text = remaining.joined(separator: ",")
                if remaining.isEmpty { typing = false }
            } label: {
                Image(systemName: "xmark").accessibilityLabel("Remove \(display)")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(valid(raw) ? Color.primary : Color.red)
        .padding(.horizontal, DesignSystem.compact)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
    }

    private func update(_ value: String) {
        let current = chips
        var updated = current
        if !value.isEmpty { updated.append(value) }
        let tokens = GmailRecipients.tokens(in: value)
        typing = !value.isEmpty
        if tokens.count > 1, tokens.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            updated = current + tokens.dropLast()
            typing = false
        }
        text = updated.joined(separator: ",")
    }

    private func valid(_ value: String) -> Bool {
        (try? GmailRecipients.parse(value).count) == 1
    }
}

private struct RecipientChipLayout: Layout {
    private let spacing = DesignSystem.compact

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let positions = positions(for: subviews, width: width)
        return CGSize(width: positions.map(\.maxX).max() ?? 0, height: positions.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, rect) in zip(subviews, positions(for: subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(rect.size))
        }
    }

    private func positions(for subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            let item = CGSize(width: min(size.width, width), height: size.height)
            if x > 0 && x + item.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let rect = CGRect(origin: CGPoint(x: x, y: y), size: item)
            x += item.width + spacing
            rowHeight = max(rowHeight, item.height)
            return rect
        }
    }
}
