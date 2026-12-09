#if os(macOS)
import SwiftUI

struct TaskAgentTake: View {
    let points: [String]
    @State private var expanded = false
    private let previewCount = 3
    private let previewLimit = 110

    var body: some View {
        GroupBox("Agent’s take") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array((expanded ? points : Array(points.prefix(previewCount))).enumerated()), id: \.offset) { _, point in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").accessibilityHidden(true)
                        Text(formattedPoint(point))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if points.count > previewCount || points.contains(where: { plainText($0).count > previewLimit }) {
                    Button(expanded ? "Show less" : "More") { expanded.toggle() }.buttonStyle(.link)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func plainText(_ point: String) -> String {
        TaskDetailText.links(in: point).text.replacingOccurrences(of: "**", with: "")
    }

    private func formattedPoint(_ point: String) -> AttributedString {
        var text = plainText(point)
        if !expanded && text.count > previewLimit {
            let prefix = text.prefix(previewLimit - 1)
            let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
            text = String(prefix[..<end]) + "…"
        }
        var result = AttributedString(text)
        let end = result.characters.firstIndex(where: \.isWhitespace) ?? result.endIndex
        result[result.startIndex..<end].inlinePresentationIntent = .stronglyEmphasized
        return result
    }
}

struct TaskNextSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Next steps").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, instruction in
                let step = TaskDetailText.step(instruction)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        TaskDetailParagraph(text: step.lead, bold: !step.body.isEmpty)
                        if !step.body.isEmpty {
                            TaskDetailParagraph(text: step.body).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct TaskActionHistory: View {
    let entries: [TaskDetailText.HistoryEntry]
    let item: TodoItem
    @State private var expanded = false

    var body: some View {
        let history = datedEntries
        if !history.isEmpty {
            DisclosureGroup("Details & history", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .leading, spacing: 9) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).fontWeight(.semibold)
                                if let date = entry.dateLabel {
                                    Text(date).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            ForEach(Array(entry.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                TaskDetailParagraph(text: paragraph)
                            }
                        }
                    }
                }
                .padding(.top, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 470, alignment: .leading)
        }
    }

    private var datedEntries: [TaskDetailText.HistoryEntry] {
        return entries.map { entry in
            var dated = entry
            if entry.dateLabel == nil, let updated = item.updatedAt {
                dated.dateLabel = updated.formatted(date: .abbreviated, time: .shortened)
                dated.date = updated
            }
            return dated
        }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

private struct TaskDetailParagraph: View {
    let text: String
    var bold = false
    var body: some View {
        let content = TaskDetailText.links(in: text)
        let paragraphs = TaskDetailText.readableBlocks(content.text)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .fontWeight(bold ? .semibold : nil)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(content.urls, id: \.self) { TaskLinkPill(url: $0) }
        }
    }
}

struct TaskLinkPill: View {
    let url: URL

    var body: some View {
        Link(destination: url) {
            Label(TaskDetailText.linkLabel(url), systemImage: "link")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .help(url.absoluteString)
    }
}
#endif
