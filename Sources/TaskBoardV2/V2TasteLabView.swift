import SwiftUI

// MARK: - Design & Voice Taste Lab Workspace (Unvoted Focus Deck + All-Done Screen + Collapsible Completed Drawer)

struct V2TasteLabView: View {
    let tasteStore: V2TasteLabStore
    let learningStore: V2LearningStore

    @State private var selectedDomain: V2TasteDomain? = nil
    @State private var currentIndex: Int = 0
    @State private var editingCompletedID: String? = nil
    @State private var pendingSide: String? = nil
    @State private var whyNoteText: String = ""
    @State private var replayNonce: Int = 0
    @State private var showDNAPreview: Bool = false
    @State private var showCompletedDrawer: Bool = false

    private var unvotedComparisons: [V2ABComparison] {
        tasteStore.unvotedComparisons(for: selectedDomain)
    }

    private var completedComparisons: [V2ABComparison] {
        tasteStore.completedComparisons(for: selectedDomain)
    }

    private var activeComparison: V2ABComparison? {
        if let editID = editingCompletedID,
           let match = tasteStore.allComparisons.first(where: { $0.id == editID }) {
            return match
        }
        guard !unvotedComparisons.isEmpty else { return nil }
        let safe = max(0, min(currentIndex, unvotedComparisons.count - 1))
        return unvotedComparisons[safe]
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                headerControls

                if let banner = tasteStore.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(V2Theme.focusBlue)
                        Text(banner)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }

                if let comp = activeComparison {
                    comparisonArena(comp)
                } else {
                    allCompletedCard
                }

                if !completedComparisons.isEmpty {
                    completedDrawerSection
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: 1040, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(V2Theme.windowBackground)
        .onChange(of: selectedDomain) { _, _ in
            editingCompletedID = nil
            currentIndex = 0
            syncDraftFromActive()
        }
        .onChange(of: currentIndex) { _, _ in
            syncDraftFromActive()
        }
        .onChange(of: editingCompletedID) { _, _ in
            syncDraftFromActive()
        }
        .onAppear {
            currentIndex = 0
            syncDraftFromActive()
        }
        .sheet(isPresented: $showDNAPreview) {
            dnaPreviewSheet
        }
    }

    // MARK: - Top Filter & Progress Bar

    private var headerControls: some View {
        HStack(alignment: .center, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    domainChip(
                        nil,
                        title: "All",
                        remaining: tasteStore.unvotedComparisons(for: nil).count
                    )
                    ForEach(V2TasteDomain.allCases, id: \.self) { domain in
                        domainChip(
                            domain,
                            title: domain.label,
                            remaining: tasteStore.unvotedComparisons(for: domain).count
                        )
                    }
                }
            }

            Spacer(minLength: 8)

            if tasteStore.generating {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Crafting 3 DNA picks...")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(V2Theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            } else {
                Text("\(tasteStore.votedCount) calibrated")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(V2Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(V2Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
            }

            if selectedDomain == nil || selectedDomain == .motion || selectedDomain == .visualUI {
                V2SecondaryButton(title: "Replay Motion", systemImage: "play.fill", compact: true) {
                    replayNonce += 1
                }
            }

            V2SecondaryButton(title: "View DNA.md", systemImage: "doc.text", compact: true) {
                showDNAPreview = true
            }
        }
    }

    private func domainChip(_ domain: V2TasteDomain?, title: String, remaining: Int) -> some View {
        let active = selectedDomain == domain
        return Button {
            withAnimation(V2Theme.snappy) { selectedDomain = domain }
        } label: {
            HStack(spacing: 5) {
                if let domain {
                    Image(systemName: domain.systemImage)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                if remaining > 0 {
                    Text("\(remaining)")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(active ? V2Theme.primaryForeground.opacity(0.18) : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(active ? Color.clear : V2Theme.border, lineWidth: 1))
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.doneGreen)
                }
            }
            .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? V2Theme.primaryFill : V2Theme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.clear : V2Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Side-by-Side Comparison Arena (Active Unvoted Deck Only)

    private func comparisonArena(_ comp: V2ABComparison) -> some View {
        let existingVote = tasteStore.vote(for: comp.id)
        let activeSide = pendingSide ?? existingVote?.chosenSide
        let isEditingPast = editingCompletedID != nil

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        V2StyledChip(
                            text: comp.domain.label,
                            tint: comp.domain.accentColor,
                            style: .outline
                        )

                        Text(comp.axis)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)

                        if existingVote != nil {
                            Label("Editing Saved Pick", systemImage: "pencil.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(V2Theme.doneGreen)
                        }
                    }

                    Text(comp.prompt)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(V2Theme.textPrimary)

                    Text(comp.whyItMatters)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textSecondary)
                }

                Spacer()

                if isEditingPast {
                    V2SecondaryButton(title: "Close Edit", systemImage: "xmark", compact: true) {
                        editingCompletedID = nil
                    }
                } else {
                    HStack(spacing: 6) {
                        Text("\(min(currentIndex + 1, unvotedComparisons.count)) of \(unvotedComparisons.count) left")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.trailing, 4)

                        V2IconCircleButton(systemImage: "chevron.left", size: 28, iconSize: 11, disabled: currentIndex <= 0, helpText: "Previous") {
                            currentIndex = max(0, currentIndex - 1)
                        }
                        V2IconCircleButton(systemImage: "chevron.right", size: 28, iconSize: 11, disabled: currentIndex >= unvotedComparisons.count - 1, helpText: "Next") {
                            currentIndex = min(unvotedComparisons.count - 1, currentIndex + 1)
                        }
                    }
                }
            }

            HStack(alignment: .top, spacing: 14) {
                abOptionCard(option: comp.optionA, isSelected: activeSide == "A") {
                    withAnimation(V2Theme.snappy) { pendingSide = "A" }
                }
                abOptionCard(option: comp.optionB, isSelected: activeSide == "B") {
                    withAnimation(V2Theme.snappy) { pendingSide = "B" }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "text.bubble.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.focusBlue)
                    Text("Explain why you prefer Option \(activeSide ?? "A/B") (optional, +15 bonus XP - agents learn your exact reasoning)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(comp.quickReasons, id: \.self) { chip in
                            Button {
                                appendQuickReason(chip)
                            } label: {
                                Text("+ \(chip)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(V2Theme.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 10) {
                    TextField("e.g. Cleaner borders, sharper hierarchy, or tighter wording...", text: $whyNoteText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                    V2PrimaryButton(
                        title: existingVote == nil ? "Save Preference & Next" : "Update Preference",
                        systemImage: "checkmark.circle.fill",
                        disabled: activeSide == nil
                    ) {
                        if let chosen = activeSide {
                            saveAndAdvance(comp: comp, side: chosen)
                        }
                    }
                }
            }
            .padding(14)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            // Remaining queue strip (only unvoted items)
            if !isEditingPast && unvotedComparisons.count > 1 {
                remainingStrip
            }
        }
    }

    private func abOptionCard(option: V2ABOption, isSelected: Bool, onSelect: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text("OPTION \(option.side)")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(isSelected ? V2Theme.primaryForeground : V2Theme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(isSelected ? V2Theme.primaryFill : V2Theme.surfaceRaised, in: Capsule())

                Text(option.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.borderStrong)
            }

            V2TastePreviewSurface(preview: option.preview, replayNonce: replayNonce)

            Text(option.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(V2Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                ForEach(option.tokenTags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            isSelected ? V2Theme.surfaceRaised : V2Theme.surface,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? V2Theme.textPrimary : V2Theme.border, lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onSelect()
        }
    }

    private var remainingStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(unvotedComparisons.enumerated()), id: \.element.id) { idx, item in
                    let isCurrent = idx == currentIndex
                    Button {
                        currentIndex = idx
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "circle")
                                .font(.system(size: 9))
                                .foregroundStyle(isCurrent ? V2Theme.focusBlue : V2Theme.textTertiary)
                            Text(item.axis)
                                .font(.system(size: 11, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? V2Theme.textPrimary : V2Theme.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(isCurrent ? V2Theme.surfaceRaised : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(isCurrent ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - "All Games Completed for Today!" State

    private var allCompletedCard: some View {
        let domainTitle = selectedDomain?.label
        let headline = domainTitle == nil
            ? "All games completed for today!"
            : "All \(domainTitle!) picks completed for today!"
        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(V2Theme.surfaceRaised)
                    .frame(width: 48, height: 48)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(V2Theme.doneGreen)
            }

            VStack(spacing: 6) {
                Text(headline)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("\(tasteStore.votedCount) preferences are compiled live into ~/.taskboard/memory/design-and-voice-dna.md and active across all 11 agents.")
                    .font(.system(size: 13))
                    .foregroundStyle(V2Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }

            if tasteStore.generating {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Reading your Design & Voice DNA to craft 3 new A/B challenges...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            HStack(spacing: 10) {
                if selectedDomain != nil && tasteStore.remainingCount > 0 {
                    V2SecondaryButton(title: "Back to All (\(tasteStore.remainingCount) left)", systemImage: "square.grid.2x2") {
                        withAnimation(V2Theme.snappy) { selectedDomain = nil }
                    }
                }
                V2PrimaryButton(
                    title: tasteStore.generating ? "Loading Fresh Challenges..." : "Load 3 Fresh Challenges",
                    systemImage: "sparkles",
                    disabled: tasteStore.generating
                ) {
                    Task {
                        let added = await tasteStore.generateFreshPairs(domain: selectedDomain)
                        if added > 0 {
                            currentIndex = 0
                            syncDraftFromActive()
                        }
                    }
                }
                V2SecondaryButton(title: "View Live DNA.md", systemImage: "doc.text") {
                    showDNAPreview = true
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 36)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
    }

    // MARK: - Collapsible Completed Picks Drawer (Hidden by Default)

    private var completedDrawerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(V2Theme.snappy) {
                    showCompletedDrawer.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: showCompletedDrawer ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(V2Theme.textTertiary)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(V2Theme.doneGreen)
                    Text("Completed (\(completedComparisons.count))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)
                    Spacer()
                    Text(showCompletedDrawer ? "Hide" : "Review or edit past picks")
                        .font(.system(size: 11.5))
                        .foregroundStyle(V2Theme.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)

            if showCompletedDrawer {
                VStack(spacing: 6) {
                    ForEach(completedComparisons) { item in
                        if let v = tasteStore.vote(for: item.id) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.domain.systemImage)
                                    .font(.system(size: 11))
                                    .foregroundStyle(item.domain.accentColor)
                                    .frame(width: 18, height: 18)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.axis)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Text("Picked \(v.chosenSide): \(v.chosenTitle)")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(V2Theme.doneGreen)
                                            .lineLimit(1)
                                    }
                                    if !v.whyNote.isEmpty {
                                        Text("\"\(v.whyNote)\"")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(V2Theme.textSecondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                Button("Edit") {
                                    withAnimation(V2Theme.snappy) {
                                        editingCompletedID = item.id
                                    }
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(V2Theme.focusBlue)
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }
            }
        }
    }

    private var dnaPreviewSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Live Design & Voice DNA")
                        .font(.system(size: 16, weight: .bold))
                    Text("~/.taskboard/memory/design-and-voice-dna.md (auto-injected into all 11 agents)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Spacer()
                V2PrimaryButton(title: "Done", systemImage: "checkmark") {
                    showDNAPreview = false
                }
            }
            Divider()
            ScrollView {
                Text(tasteStore.compiledDNAMarkdown())
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(V2Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(18)
        .frame(width: 680, height: 500)
    }

    // MARK: - Helpers

    private func syncDraftFromActive() {
        guard let comp = activeComparison else {
            pendingSide = nil
            whyNoteText = ""
            return
        }
        if let existing = tasteStore.vote(for: comp.id) {
            pendingSide = existing.chosenSide
            whyNoteText = existing.whyNote
        } else {
            pendingSide = nil
            whyNoteText = ""
        }
    }

    private func appendQuickReason(_ chip: String) {
        let trimmed = whyNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            whyNoteText = chip
        } else if !trimmed.lowercased().contains(chip.lowercased()) {
            whyNoteText = "\(trimmed); \(chip)"
        }
    }

    private func saveAndAdvance(comp: V2ABComparison, side: String) {
        let note = whyNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = tasteStore.recordVote(for: comp, side: side, whyNote: note)
        let bonusXP = result.isFirstVote ? (40 + (note.isEmpty ? 0 : 15)) : 10
        learningStore.recordTasteLabXP(
            points: bonusXP,
            headline: result.isFirstVote ? "Design & Voice DNA Updated!" : "Preference Refined!",
            subtitle: "\(comp.axis): Picked Option \(result.vote.chosenSide) (\(result.vote.chosenTitle))"
        )

        if editingCompletedID != nil {
            editingCompletedID = nil
        } else {
            // Item automatically leaves unvotedComparisons; clamp index smoothly
            let remaining = unvotedComparisons.count
            if remaining == 0 {
                currentIndex = 0
            } else if currentIndex >= remaining {
                currentIndex = remaining - 1
            }
        }
        syncDraftFromActive()
    }
}
