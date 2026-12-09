#if os(macOS)
import AppKit
import Shared
import SwiftUI

// MARK: - Placeholder Slot & Template Model

struct V2PlaceholderSlot: Identifiable, Equatable, Sendable {
    let id: String
    let index: Int
    let rawToken: String
    let inSubject: Bool
    let label: String
    let hint: String
    let quickOptions: [String]
}

struct V2PlaceholderTemplate: Equatable, Sendable {
    let templateSubject: String
    let templateBody: String
    let slots: [V2PlaceholderSlot]

    var isEmpty: Bool { slots.isEmpty }

    static func sentinel(for index: Int) -> String {
        "\u{2060}__V2_SLOT_\(index)__\u{2060}"
    }

    /// Scans `subject` and `body` for every placeholder occurrence (`[need: ...]`, `[TODO ...]`,
    /// `[link]`, `<insert ...>`, `{{...}}`, `XXX`, `TBD`) preserving distinct indices even when
    /// the same token text (e.g. `[need: confirm]`) appears multiple times in different clauses.
    static func extract(subject: String, body: String) -> V2PlaceholderTemplate {
        var nextIndex = 0
        var allSlots: [V2PlaceholderSlot] = []

        let (tplSubject, subjSlots) = extractInSingleText(
            subject,
            inSubject: true,
            startIndex: &nextIndex
        )
        allSlots.append(contentsOf: subjSlots)

        let (tplBody, bodySlots) = extractInSingleText(
            body,
            inSubject: false,
            startIndex: &nextIndex
        )
        allSlots.append(contentsOf: bodySlots)

        return V2PlaceholderTemplate(
            templateSubject: tplSubject,
            templateBody: tplBody,
            slots: allSlots
        )
    }

    /// Renders the live subject and body by substituting every non-empty user answer into its slot
    /// while leaving empty slots as their original `[need: ...]` token so Send stays honestly locked.
    func render(values: [String: String]) -> (subject: String, body: String) {
        var subj = templateSubject
        var body = templateBody
        for slot in slots {
            let marker = Self.sentinel(for: slot.index)
            let entered = (values[slot.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = entered.isEmpty ? slot.rawToken : entered
            if slot.inSubject {
                subj = subj.replacingOccurrences(of: marker, with: replacement)
            } else {
                body = body.replacingOccurrences(of: marker, with: replacement)
            }
        }
        return (subj, body)
    }

    private static func extractInSingleText(
        _ text: String,
        inSubject: Bool,
        startIndex: inout Int
    ) -> (template: String, slots: [V2PlaceholderSlot]) {
        let nonOverlapping = V2DraftParser.detectPlaceholderOccurrences(in: text)
        guard !nonOverlapping.isEmpty else { return (text, []) }

        // Build slots in reading order and construct template with unique sentinels
        var slots: [V2PlaceholderSlot] = []
        var templateOut = ""
        var cursor = text.startIndex

        for item in nonOverlapping {
            templateOut += String(text[cursor..<item.range.lowerBound])
            let slotIdx = startIndex
            startIndex += 1
            templateOut += Self.sentinel(for: slotIdx)
            cursor = item.range.upperBound

            let beforeContext = extractClauseBefore(in: text, before: item.range.lowerBound)
            let afterContext = extractClauseAfter(in: text, after: item.range.upperBound)
            let parsed = deriveLabelHintAndOptions(
                rawToken: item.token,
                beforeClause: beforeContext,
                afterClause: afterContext,
                inSubject: inSubject,
                slotNumber: slotIdx + 1
            )
            slots.append(V2PlaceholderSlot(
                id: "slot-\(slotIdx)",
                index: slotIdx,
                rawToken: item.token,
                inSubject: inSubject,
                label: parsed.label,
                hint: parsed.hint,
                quickOptions: parsed.quickOptions
            ))
        }
        templateOut += String(text[cursor...])
        return (templateOut, slots)
    }

    private static func extractClauseBefore(in text: String, before index: String.Index) -> String {
        let prefix = String(text[..<index])
        // Look at the current line first
        let currentLine = prefix.components(separatedBy: "\n").last ?? prefix
        // Split at sentence / comma / semicolon boundaries to find the immediate lead-in phrase
        let delimiters = CharacterSet(charactersIn: ".,;!?")
        var segments = currentLine
            .components(separatedBy: delimiters)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // Ignore fragments that are themselves previous placeholders
        while let last = segments.last, last.hasPrefix("[") && last.hasSuffix("]") {
            segments.removeLast()
        }
        var candidate = segments.last ?? currentLine.trimmingCharacters(in: .whitespacesAndNewlines)

        // If the immediate clause is "Investment: pilot cost", prefer "pilot cost" (the sub-label after ":")
        if let colonRange = candidate.range(of: ":", options: .backwards) {
            let afterColon = String(candidate[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let beforeColon = String(candidate[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if afterColon.count >= 3 {
                candidate = afterColon
            } else if !beforeColon.isEmpty {
                candidate = beforeColon
            }
        }
        return candidate
    }

    private static func extractClauseAfter(in text: String, after index: String.Index) -> String {
        let suffix = String(text[index...])
        let line = suffix.components(separatedBy: "\n").first ?? suffix
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(48))
    }

    static func innerText(of rawToken: String) -> String {
        var s = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("[") { s = String(s.dropFirst()) }
        if s.hasSuffix("]") { s = String(s.dropLast()) }
        if s.hasPrefix("{{") { s = String(s.dropFirst(2)) }
        if s.hasSuffix("}}") { s = String(s.dropLast(2)) }
        if s.hasPrefix("<") { s = String(s.dropFirst()) }
        if s.hasSuffix(">") { s = String(s.dropLast()) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["need:", "todo:", "todo", "insert "]
        let low = s.lowercased()
        for pref in prefixes where low.hasPrefix(pref) {
            s = String(s.dropFirst(pref.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return s
    }

    private static func deriveLabelHintAndOptions(
        rawToken: String,
        beforeClause: String,
        afterClause: String,
        inSubject: Bool,
        slotNumber: Int
    ) -> (label: String, hint: String, quickOptions: [String]) {
        let inner = innerText(of: rawToken)
        let cleanBefore = cleanContextLabel(beforeClause)
        let quickOptions = extractQuickOptions(from: inner)

        let genericHints: Set<String> = [
            "confirm", "tbd", "xxx", "link", "price", "date", "name", "value", "details", "info"
        ]
        let innerLower = inner.lowercased()

        // Decide the sharpest Column 1 label and optional helper hint
        var label: String
        var hint: String

        if !cleanBefore.isEmpty && cleanBefore.count <= 44 {
            label = sentenceCase(cleanBefore)
            if !inner.isEmpty && innerLower != cleanBefore.lowercased() {
                hint = inner
            } else {
                hint = ""
            }
        } else if !inner.isEmpty && !genericHints.contains(innerLower) {
            // Token itself describes what is needed (e.g. "price for this setup" or "implementation schedule")
            if inner.count <= 42 {
                label = sentenceCase(inner)
                hint = ""
            } else {
                let firstClause = inner.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? inner
                label = sentenceCase(String(firstClause.prefix(40)))
                hint = inner
            }
        } else {
            if inSubject {
                label = "Subject detail"
            } else if !afterClause.isEmpty, afterClause.count <= 32 {
                label = sentenceCase(cleanContextLabel(afterClause))
            } else {
                label = "Detail #\(slotNumber)"
            }
            hint = inner
        }

        // Refine common awkward phrasing like "With measurable change in AI answers expected after"
        let labelLow = label.lowercased()
        if labelLow.hasPrefix("with measurable change") {
            label = "Expected timeline for results"
        } else if labelLow.hasPrefix("estimated, not guaranteed") {
            label = "Estimated results (non-guaranteed)"
        } else if labelLow == "strategy" && innerLower.contains("20 or 30") {
            label = "Monthly Reddit comments"
        } else if labelLow.hasPrefix("pricing would be") {
            label = "Pricing"
        }

        if label.isEmpty {
            label = "Detail #\(slotNumber)"
        }
        return (label, hint, quickOptions)
    }

    private static func cleanContextLabel(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip leading conjunctions / filler words
        let leadNoise = [
            "and ", "or ", "with ", "plus ", "for ", "the ", "a ", "an ",
            "then ", "also ", "just ", "our ", "your "
        ]
        var changed = true
        while changed {
            changed = false
            let low = s.lowercased()
            for noise in leadNoise where low.hasPrefix(noise) && s.count > noise.count + 4 {
                s = String(s.dropFirst(noise.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
                break
            }
        }
        // Strip trailing prepositions/punctuation when a label ends cleanly before them
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: ":-–—([{\"' "))
        // If clause is too long (full sentence), keep only the last 3-5 meaningful words
        let words = s.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 6 {
            // Check if there is a colon or "is / are / be" pivot
            if let lastPivot = words.lastIndex(where: { ["is", "are", "be", "covers", "cost", "fee", "after", "for"].contains($0.lowercased()) }),
               lastPivot >= 1 && lastPivot < words.count - 1 {
                let tail = words[(lastPivot + 1)...].joined(separator: " ")
                if tail.count >= 4 { return tail }
            }
            return words.suffix(5).joined(separator: " ")
        }
        return s
    }

    private static func sentenceCase(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    /// Extracts optional 1-click quick-pick values from obvious choice hints:
    /// - `"20 or 30"` -> `["20", "30"]`
    /// - `"none or list"` -> `["None"]`
    /// - `"confirm, Reddit Growth is US$2,000/month for 30 contributions"` -> `["US$2,000/month"]`
    /// - `"yes, we still need ... / no, we have all ..."` -> up to 2 short options
    static func extractQuickOptions(from hint: String) -> [String] {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let low = trimmed.lowercased()

        // Pattern 1: "20 or 30" / "A or B" (short simple choices)
        if let m = trimmed.firstMatch(of: #/(?i)^([A-Za-z0-9$%.,+\-]{1,18})\s+or\s+([A-Za-z0-9$%.,+\-]{1,18})$/#) {
            let a = String(m.1).trimmingCharacters(in: .whitespaces)
            let b = String(m.2).trimmingCharacters(in: .whitespaces)
            if b.lowercased() == "list" || b.lowercased() == "other" || b.lowercased() == "specify" {
                return [sentenceCase(a)]
            }
            return [a, b]
        }

        // Pattern 2: "none or ..."
        if low.hasPrefix("none or ") {
            return ["None"]
        }

        // Pattern 3: Quoted/suggested price inside hint like "US$2,000/month" or "$1,500/mo"
        if let priceMatch = trimmed.firstMatch(of: #/((?:US)?\$[0-9,]+(?:\.[0-9]{2})?(?:\s*\/\s*(?:mo|month|year|yr))?)/#) {
            let price = String(priceMatch.1)
            if low.contains("confirm") {
                return [price]
            }
        }

        // Pattern 4: Explicit slash options if reasonably short
        if trimmed.contains(" / ") {
            let parts = trimmed.components(separatedBy: " / ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 42 && !$0.contains("(") }
            if parts.count == 2 {
                return parts
            }
        }

        return []
    }

    // MARK: - Self-Test

    static func selfTest() -> [String] {
        var failures: [String] = []

        let marcoSubject = "Re: Reddit engagement services - Latin American education sector"
        let marcoBody = """
        Hi Marco,
        Thanks for the case, really useful to scope this. Here's our written proposal for the pilot.
        Strategy: [need: 20 or 30] authentic Spanish-language Reddit contributions focused on the program's gaps.
        Investment: pilot cost [need: pilot price], recurring fee after the pilot [need: confirm, Reddit Growth is US$2,000/month for 30 contributions], minimum commitment [need: confirm], additional costs [need: none or list].
        Timeline: [need: implementation schedule], with measurable change in AI answers expected after [need: realistic estimate].
        Results: Estimated, not guaranteed: [need: targets for spontaneous visibility and recommendation rate]. Comparable results: [need: Spanish-language or nearest case study].
        Thanks,
        Alex
        """

        let tpl = extract(subject: marcoSubject, body: marcoBody)
        if tpl.slots.count != 9 {
            failures.append("Marco fixture expected 9 distinct slots, got \(tpl.slots.count): \(tpl.slots.map(\.label))")
        }
        if tpl.slots.first?.quickOptions != ["20", "30"] {
            failures.append("Expected quick options ['20', '30'] on slot 0, got \(tpl.slots.first?.quickOptions ?? [])")
        }
        if let addCosts = tpl.slots.first(where: { $0.label.lowercased().contains("additional") }),
           addCosts.quickOptions != ["None"] {
            failures.append("Expected quick option ['None'] on Additional costs, got \(addCosts.quickOptions)")
        }

        // Partial fill keeps unfilled tokens visible and replaces filled ones live
        var values: [String: String] = [:]
        if let first = tpl.slots.first {
            values[first.id] = "30"
        }
        let partial = tpl.render(values: values)
        if !partial.body.contains("Strategy: 30 authentic") {
            failures.append("Partial render did not inject '30' live into Strategy: \(partial.body)")
        }
        let remainingAfterPartial = V2DraftParser.detectPlaceholders(in: partial.subject + "\n" + partial.body)
        if remainingAfterPartial.count != 8 {
            failures.append("Expected 8 placeholders remaining after filling 1 of 9, got \(remainingAfterPartial.count)")
        }

        // Full fill unlocks Send (0 placeholders remaining)
        for slot in tpl.slots {
            values[slot.id] = "Filled-\(slot.index)"
        }
        let full = tpl.render(values: values)
        let remainingAfterFull = V2DraftParser.detectPlaceholders(in: full.subject + "\n" + full.body)
        if !remainingAfterFull.isEmpty {
            failures.append("Full render still had placeholders: \(remainingAfterFull)")
        }

        // Duplicate identical tokens must stay distinct slots
        let dupBody = "Item A: [need: confirm]. Item B: [need: confirm]."
        let dupTpl = extract(subject: "", body: dupBody)
        if dupTpl.slots.count != 2 {
            failures.append("Duplicate [need: confirm] collapsed into \(dupTpl.slots.count) slots instead of 2")
        } else {
            let dupRendered = dupTpl.render(values: [dupTpl.slots[0].id: "Yes", dupTpl.slots[1].id: "3 months"])
            if dupRendered.body != "Item A: Yes. Item B: 3 months." {
                failures.append("Duplicate token render mismatch: \(dupRendered.body)")
            }
        }

        return failures
    }
}

// MARK: - Interactive Two-Column Fill-In Table + Live Sync + Regenerate CTA

struct V2PlaceholderFillerCard: View {
    let itemID: String
    let taskSnapshot: V2TaskChatSnapshot
    let isSlack: Bool
    @Binding var subject: String
    @Binding var bodyText: String
    var compact: Bool = false
    var isDisabled: Bool = false
    var onRegenerated: ((String) -> Void)? = nil

    @State private var syncedItemID: String = ""
    @State private var template: V2PlaceholderTemplate = V2PlaceholderTemplate(templateSubject: "", templateBody: "", slots: [])
    @State private var values: [String: String] = [:]
    @State private var isCollapsed: Bool = false
    @State private var isRegenerating: Bool = false
    @State private var regenerateError: String? = nil
    @State private var preRegenerateSnapshot: (subject: String, body: String)? = nil
    @State private var lastAppliedRender: (subject: String, body: String)? = nil
    @State private var regenerateTask: Task<Void, Never>? = nil

    private func computeFilledCount() -> Int {
        template.slots.filter { !(values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    private func computeRemainingPlaceholdersCount() -> Int {
        let combined = isSlack ? bodyText : (subject + "\n" + bodyText)
        return V2DraftParser.detectPlaceholderOccurrences(in: combined).count
    }

    var body: some View {
        Group {
            if !template.slots.isEmpty {
                cardContent
            }
        }
        .onAppear {
            bootstrapIfNeeded()
        }
        .onDisappear {
            regenerateTask?.cancel()
            regenerateTask = nil
        }
        .onChange(of: itemID) { _, _ in
            resetAndBootstrap()
        }
        .onChange(of: bodyText) { _, newBody in
            handleExternalDraftChange(newSubject: subject, newBody: newBody)
        }
        .onChange(of: subject) { _, newSubject in
            handleExternalDraftChange(newSubject: newSubject, newBody: bodyText)
        }
    }

    private var cardContent: some View {
        let remaining = computeRemainingPlaceholdersCount()
        let filledCount = computeFilledCount()
        let allFilled = !template.slots.isEmpty && remaining == 0
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let borderTint = allFilled ? V2Theme.doneGreen.opacity(0.36) : V2Theme.revisionOrange.opacity(0.36)
        let leftColWidth: CGFloat = compact ? 142 : 230

        return VStack(alignment: .leading, spacing: 0) {
            // Header strip
            Button {
                withAnimation(V2Theme.snappy) {
                    isCollapsed.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: allFilled ? "checkmark.circle.fill" : "list.bullet.rectangle.portrait")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(allFilled ? V2Theme.doneGreen : V2Theme.revisionOrange)

                    Text(allFilled ? "Details filled in" : "Fill in details to unlock Send")
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("\(filledCount)/\(template.slots.count)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(allFilled ? V2Theme.doneGreen : V2Theme.revisionOrange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (allFilled ? V2Theme.doneGreen : V2Theme.revisionOrange).opacity(0.12),
                            in: Capsule()
                        )

                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .padding(.horizontal, compact ? 10 : 12)
                .padding(.vertical, compact ? 8 : 9)
                .background(V2Theme.surfaceSubtle)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                Rectangle().fill(V2Theme.border).frame(height: 1)

                // Column labels row
                HStack(spacing: 0) {
                    Text("ASKING FOR")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.textTertiary)
                        .frame(width: leftColWidth, alignment: .leading)
                        .padding(.horizontal, compact ? 10 : 12)
                        .padding(.vertical, 6)

                    Rectangle().fill(V2Theme.borderSubtle).frame(width: 1)

                    Text("YOUR ANSWER (UPDATES DRAFT LIVE)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, compact ? 10 : 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(V2Theme.surfaceSubtle.opacity(0.65))

                Rectangle().fill(V2Theme.border).frame(height: 1)

                // Two-column rows
                ForEach(Array(template.slots.enumerated()), id: \.element.id) { idx, slot in
                    if idx > 0 {
                        Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)
                    }
                    placeholderRow(slot, rowIndex: idx, leftColWidth: leftColWidth)
                }

                Rectangle().fill(V2Theme.border).frame(height: 1)

                // Footer strip: Regenerate based on this data CTA + Undo
                HStack(spacing: 8) {
                    V2SecondaryButton(
                        title: isRegenerating ? "Regenerating…" : "Regenerate based on this data",
                        systemImage: isRegenerating ? "hourglass" : "sparkles",
                        compact: true,
                        disabled: isDisabled || isRegenerating || filledCount == 0
                    ) {
                        regenerateWithFilledData()
                    }
                    .help("Rewrite the draft smoothly around the answers you entered above")

                    if let previous = preRegenerateSnapshot, !isRegenerating {
                        V2GhostButton(title: "Undo", systemImage: "arrow.uturn.backward", compact: true) {
                            subject = previous.subject
                            bodyText = previous.body
                            preRegenerateSnapshot = nil
                            onRegenerated?("Restored draft before regenerate")
                        }
                        .help("Restore the draft before regenerating")
                    }

                    Spacer(minLength: 4)

                    if isRegenerating {
                        ProgressView()
                            .controlSize(.mini)
                    } else if filledCount > 0 && !compact {
                        Text(allFilled ? "Draft updated live" : "\(template.slots.count - filledCount) left")
                            .font(V2Theme.micro)
                            .foregroundStyle(allFilled ? V2Theme.doneGreen : V2Theme.textTertiary)
                    }
                }
                .padding(.horizontal, compact ? 10 : 12)
                .padding(.vertical, compact ? 8 : 9)
                .background(V2Theme.surfaceSubtle.opacity(0.5))

                if let regenerateError, !regenerateError.isEmpty {
                    Text(V2PlainText.humanize(regenerateError))
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.dangerRed)
                        .padding(.horizontal, compact ? 10 : 12)
                        .padding(.bottom, 8)
                }
            }
        }
        .background(V2Theme.surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(borderTint, lineWidth: 1))
    }

    private func placeholderRow(_ slot: V2PlaceholderSlot, rowIndex: Int, leftColWidth: CGFloat) -> some View {
        let currentVal = values[slot.id] ?? ""
        let isFilled = !currentVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rowBG: Color = rowIndex.isMultiple(of: 2) ? V2Theme.surface : V2Theme.surfaceSubtle.opacity(0.35)

        let fieldBinding = Binding<String>(
            get: { values[slot.id] ?? "" },
            set: { newValue in
                values[slot.id] = newValue
                applyValuesToDraft()
            }
        )

        return HStack(alignment: .top, spacing: 0) {
            // Left column: what the agent is asking for
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isFilled ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isFilled ? V2Theme.doneGreen : V2Theme.revisionOrange)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.label)
                        .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !slot.hint.isEmpty {
                        Text(slot.hint)
                            .font(.system(size: compact ? 10 : 10.5))
                            .foregroundStyle(V2Theme.textTertiary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 7.5 : 8.5)
            .frame(width: leftColWidth, alignment: .topLeading)

            Rectangle().fill(V2Theme.borderSubtle).frame(width: 1)

            // Right column: user input + optional 1-click chips
            VStack(alignment: .leading, spacing: 5) {
                TextField(
                    slot.hint.isEmpty ? "Type answer…" : String(slot.hint.prefix(46)),
                    text: fieldBinding
                )
                .textFieldStyle(.plain)
                .font(.system(size: compact ? 12 : 12.5, weight: .medium))
                .foregroundStyle(V2Theme.textPrimary)
                .disabled(isDisabled || isRegenerating)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            isFilled ? V2Theme.doneGreen.opacity(0.42) : V2Theme.border,
                            lineWidth: 1
                        )
                )

                if !slot.quickOptions.isEmpty {
                    V2FlowLayout(spacing: 5, lineSpacing: 4) {
                        ForEach(slot.quickOptions, id: \.self) { option in
                            let selected = currentVal.trimmingCharacters(in: .whitespacesAndNewlines)
                                .caseInsensitiveCompare(option) == .orderedSame
                            Button {
                                values[slot.id] = option
                                applyValuesToDraft()
                            } label: {
                                Text(option)
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? V2Theme.focusBlue : V2Theme.textSecondary)
                                    .padding(.horizontal, 7.5)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        selected ? V2Theme.focusBlue.opacity(0.12) : V2Theme.surfaceRaised,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? V2Theme.focusBlue.opacity(0.45) : V2Theme.border,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isDisabled || isRegenerating)
                        }
                    }
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 6.5 : 7.5)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(rowBG)
    }

    // MARK: - Sync & Regeneration Logic

    private func bootstrapIfNeeded() {
        if syncedItemID != itemID {
            resetAndBootstrap()
        } else if template.slots.isEmpty {
            let extracted = V2PlaceholderTemplate.extract(
                subject: isSlack ? "" : subject,
                body: bodyText
            )
            if !extracted.slots.isEmpty {
                template = extracted
            }
        }
    }

    private func resetAndBootstrap() {
        regenerateTask?.cancel()
        regenerateTask = nil
        syncedItemID = itemID
        values = [:]
        isCollapsed = false
        isRegenerating = false
        regenerateError = nil
        preRegenerateSnapshot = nil
        lastAppliedRender = nil
        template = V2PlaceholderTemplate.extract(
            subject: isSlack ? "" : subject,
            body: bodyText
        )
    }

    private func handleExternalDraftChange(newSubject: String, newBody: String) {
        if let last = lastAppliedRender,
           last.body == newBody && (isSlack || last.subject == newSubject) {
            return
        }
        // Fast bail-out when neither old template nor new draft has placeholder markers
        let combined = isSlack ? newBody : (newSubject + "\n" + newBody)
        if template.slots.isEmpty && !V2DraftParser.mightContainPlaceholder(combined) {
            return
        }
        // User edited the draft manually (or clicked Undo/Revert, or Notion sync loaded a newer draft):
        // Re-extract template from the live draft so filling another slot NEVER clobbers manual or regenerated edits!
        let reExtracted = V2PlaceholderTemplate.extract(
            subject: isSlack ? "" : newSubject,
            body: newBody
        )
        if !reExtracted.slots.isEmpty {
            template = reExtracted
            values = [:]
            lastAppliedRender = nil
        } else if !template.slots.isEmpty {
            // User manually removed/replaced all remaining placeholders directly in the editor
            let original = template.render(values: [:])
            if newBody == original.body && (isSlack || newSubject == original.subject) {
                values = [:]
                preRegenerateSnapshot = nil
            }
        }
    }

    private func applyValuesToDraft() {
        let rendered = template.render(values: values)
        lastAppliedRender = rendered
        if !isSlack && subject != rendered.subject {
            subject = rendered.subject
        }
        if bodyText != rendered.body {
            bodyText = rendered.body
        }
    }

    private func regenerateWithFilledData() {
        guard !isRegenerating else { return }
        let filledPairs: [(label: String, value: String)] = template.slots.compactMap { slot in
            let v = (values[slot.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return nil }
            return (slot.label, v)
        }
        guard !filledPairs.isEmpty else { return }

        let unfilledPairs: [(label: String, token: String)] = template.slots.compactMap { slot in
            let v = (values[slot.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard v.isEmpty else { return nil }
            return (slot.label, slot.rawToken)
        }

        let targetItemID = itemID
        let currentSubject = isSlack ? "" : subject
        let currentBody = bodyText
        preRegenerateSnapshot = (currentSubject, currentBody)
        isRegenerating = true
        regenerateError = nil

        regenerateTask?.cancel()
        regenerateTask = Task {
            do {
                let result = try await V2GeminiChatService.shared.regenerateDraft(
                    task: taskSnapshot,
                    subject: currentSubject,
                    body: currentBody,
                    isSlack: isSlack,
                    filledFields: filledPairs,
                    unfilledFields: unfilledPairs
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard itemID == targetItemID, syncedItemID == targetItemID else { return }
                    isRegenerating = false
                    regenerateTask = nil
                    let nextSubject = (!isSlack && !result.subject.isEmpty) ? result.subject : currentSubject
                    let nextBody = result.body.isEmpty ? currentBody : result.body
                    lastAppliedRender = (nextSubject, nextBody)
                    if !isSlack && !result.subject.isEmpty {
                        subject = nextSubject
                    }
                    bodyText = nextBody
                    // Re-base template on the regenerated draft so filling any remaining slots preserves the new prose
                    let remainingTemplate = V2PlaceholderTemplate.extract(
                        subject: isSlack ? "" : nextSubject,
                        body: nextBody
                    )
                    if !remainingTemplate.slots.isEmpty {
                        template = remainingTemplate
                        values = [:]
                        lastAppliedRender = nil
                    }
                    onRegenerated?("Draft regenerated with your details")
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard itemID == targetItemID, syncedItemID == targetItemID else { return }
                    isRegenerating = false
                    regenerateTask = nil
                    regenerateError = V2PlainText.friendlyError(error)
                }
            }
        }
    }
}
#endif
