import SwiftUI

// MARK: - Founder Lab View (Red-Flag Spotter + Priority Trade-Offs + Agent Decisions + Goals & Focus)

struct V2FounderLabView: View {
    let founderStore: V2FounderLabStore
    let learningStore: V2LearningStore

    @State private var mode: V2FounderLabMode = .redFlags
    @State private var currentIndex: Int = 0
    @State private var editingCompletedID: String? = nil
    @State private var selectedOptionID: String? = nil
    @State private var noteText: String = ""
    @State private var showDNASheet: Bool = false
    @State private var showCompletedDrawer: Bool = false

    // New Goal Composer
    @State private var newGoalPillar: String = "Core Product"
    @State private var newGoalTitle: String = ""
    @State private var newGoalMetric: String = ""

    private let pillars = ["Core Product", "Client Delivery", "Growth & Content", "Ops & Focus", "New Bets"]

    private var unansweredChallenges: [V2FounderChallenge] {
        founderStore.unansweredChallenges(for: mode)
    }

    private var completedChallenges: [V2FounderChallenge] {
        founderStore.completedChallenges(for: mode)
    }

    private var activeChallenge: V2FounderChallenge? {
        if let editID = editingCompletedID,
           let match = founderStore.allChallenges.first(where: { $0.id == editID }) {
            return match
        }
        guard !unansweredChallenges.isEmpty else { return nil }
        let safe = max(0, min(currentIndex, unansweredChallenges.count - 1))
        return unansweredChallenges[safe]
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                topBar

                if let banner = founderStore.statusBanner {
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

                switch mode {
                case .redFlags, .tradeOffs, .agentDecisions:
                    if let ch = activeChallenge {
                        challengeArena(ch)
                    } else {
                        allCompletedCard
                    }
                    if !completedChallenges.isEmpty {
                        completedDrawerSection
                    }
                case .goals:
                    goalsBoard
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(V2Theme.windowBackground)
        .onChange(of: mode) { _, _ in
            editingCompletedID = nil
            currentIndex = 0
            syncSelection()
        }
        .onChange(of: currentIndex) { _, _ in
            syncSelection()
        }
        .onChange(of: editingCompletedID) { _, _ in
            syncSelection()
        }
        .onAppear {
            currentIndex = 0
            syncSelection()
        }
        .sheet(isPresented: $showDNASheet) {
            dnaPreviewSheet
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(V2FounderLabMode.allCases, id: \.self) { m in
                    let active = mode == m
                    let remainingCount: Int = {
                        switch m {
                        case .redFlags, .tradeOffs, .agentDecisions:
                            return founderStore.unansweredChallenges(for: m).count
                        case .goals:
                            return founderStore.goals.filter(\.active).count
                        }
                    }()
                    Button {
                        withAnimation(V2Theme.snappy) { mode = m }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: m.systemImage)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(m.label)
                                .font(.system(size: 12, weight: active ? .semibold : .medium))
                            if m != .goals && remainingCount == 0 {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.doneGreen)
                            } else {
                                Text("\(remainingCount)")
                                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(active ? V2Theme.primaryForeground.opacity(0.18) : Color.clear, in: Capsule())
                                    .overlay(Capsule().strokeBorder(active ? Color.clear : V2Theme.border, lineWidth: 1))
                            }
                        }
                        .foregroundStyle(active ? V2Theme.primaryForeground : V2Theme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(active ? V2Theme.primaryFill : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            Spacer()

            if mode != .goals && !unansweredChallenges.isEmpty {
                V2SecondaryButton(
                    title: founderStore.generating ? "Loading 3..." : "Load 3 Fresh",
                    systemImage: "sparkles",
                    compact: true,
                    disabled: founderStore.generating
                ) {
                    Task {
                        let added = await founderStore.generateFreshChallenges(mode: mode)
                        if added > 0 {
                            currentIndex = max(0, unansweredChallenges.count - added)
                            syncSelection()
                        }
                    }
                }
            }

            V2SecondaryButton(title: "View DNA", systemImage: "doc.text", compact: true) {
                showDNASheet = true
            }
        }
    }

    private func challengeArena(_ ch: V2FounderChallenge) -> some View {
        let existing = founderStore.answers[ch.id]
        let activeOptID = selectedOptionID ?? existing?.chosenOptionID
        let isEditingPast = editingCompletedID != nil

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        V2StyledChip(
                            text: ch.category,
                            tint: V2Theme.focusBlue,
                            style: .outline
                        )

                        if existing != nil {
                            Label("Editing Saved Rule", systemImage: "pencil.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(V2Theme.doneGreen)
                        }
                    }
                    Text(ch.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(V2Theme.textPrimary)
                }
                Spacer()
                if isEditingPast {
                    V2SecondaryButton(title: "Close Edit", systemImage: "xmark", compact: true) {
                        editingCompletedID = nil
                    }
                } else {
                    HStack(spacing: 6) {
                        Text("\(min(currentIndex + 1, unansweredChallenges.count)) of \(unansweredChallenges.count) left")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textTertiary)
                        V2IconCircleButton(systemImage: "chevron.left", size: 28, iconSize: 11, disabled: currentIndex <= 0, helpText: "Previous") {
                            currentIndex = max(0, currentIndex - 1)
                        }
                        V2IconCircleButton(systemImage: "chevron.right", size: 28, iconSize: 11, disabled: currentIndex >= unansweredChallenges.count - 1, helpText: "Next") {
                            currentIndex = min(unansweredChallenges.count - 1, currentIndex + 1)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: ch.kind == "red_flag" ? "doc.text.magnifyimmglass" : (ch.kind == "agent_decision" ? "cpu.fill" : "bolt.fill"))
                        .font(.system(size: 11))
                        .foregroundStyle(ch.kind == "red_flag" ? V2Theme.revisionOrange : V2Theme.focusBlue)
                    Text(ch.artifactLabel)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                Text(ch.artifactBody)
                    .font(.system(size: 12.5, design: ch.kind == "red_flag" ? .monospaced : .default))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            Text(ch.question)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(V2Theme.textPrimary)

            VStack(spacing: 8) {
                ForEach(ch.options) { opt in
                    let selected = activeOptID == opt.id
                    Button {
                        withAnimation(V2Theme.snappy) { selectedOptionID = opt.id }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(selected ? V2Theme.focusBlue : V2Theme.borderStrong)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(opt.label)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.textPrimary)
                                Text(opt.detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(selected ? V2Theme.surfaceRaised : V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? V2Theme.textPrimary : V2Theme.border, lineWidth: selected ? 1.5 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ch.quickReasons, id: \.self) { chip in
                            Button {
                                appendChip(chip)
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
                    TextField("Add your nuance or exact rule (optional, +15 bonus XP)...", text: $noteText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                    V2PrimaryButton(
                        title: existing == nil ? "Lock In Rule & Next" : "Update Rule",
                        systemImage: "checkmark.shield.fill",
                        disabled: activeOptID == nil
                    ) {
                        if let oid = activeOptID, let opt = ch.options.first(where: { $0.id == oid }) {
                            let res = founderStore.submitAnswer(for: ch, option: opt, note: noteText)
                            let xp = res.isFirst ? (50 + (noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 15)) : 10
                            learningStore.recordTasteLabXP(
                                points: xp,
                                headline: "Founder Thinking Upgraded!",
                                subtitle: "\(ch.category): saved to all 11 agents"
                            )
                            if editingCompletedID != nil {
                                editingCompletedID = nil
                            } else {
                                let remaining = unansweredChallenges.count
                                if remaining == 0 {
                                    currentIndex = 0
                                } else if currentIndex >= remaining {
                                    currentIndex = remaining - 1
                                }
                            }
                            syncSelection()
                        }
                    }
                }
            }
            .padding(14)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
        }
    }

    // MARK: - "All Games Completed for Today!" State

    private var allCompletedCard: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(V2Theme.surfaceRaised)
                    .frame(width: 48, height: 48)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(V2Theme.doneGreen)
            }

            VStack(spacing: 6) {
                Text("All games completed for today!")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("All \(mode.label) rounds are done and live in ~/.taskboard/memory/founder-thinking-dna.md across all 11 agents.")
                    .font(.system(size: 13))
                    .foregroundStyle(V2Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            if founderStore.generating {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Building 3 fresh \(mode.label) scenarios from your goals & DNA...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            HStack(spacing: 10) {
                V2PrimaryButton(
                    title: founderStore.generating ? "Loading Fresh Challenges..." : "Load 3 Fresh Challenges",
                    systemImage: "sparkles",
                    disabled: founderStore.generating
                ) {
                    Task {
                        let added = await founderStore.generateFreshChallenges(mode: mode)
                        if added > 0 {
                            currentIndex = 0
                            syncSelection()
                        }
                    }
                }
                V2SecondaryButton(title: "View Thinking DNA", systemImage: "doc.text") {
                    showDNASheet = true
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

    // MARK: - Collapsible Completed Challenges Drawer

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
                    Text("Completed (\(completedChallenges.count))")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(V2Theme.textSecondary)
                    Spacer()
                    Text(showCompletedDrawer ? "Hide" : "Review or edit locked rules")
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
                    ForEach(completedChallenges) { item in
                        if let ans = founderStore.answers[item.id] {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.title)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(V2Theme.textPrimary)
                                        Text(item.category)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(V2Theme.textTertiary)
                                    }
                                    Text(ans.chosenLabel)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(V2Theme.doneGreen)
                                        .lineLimit(2)
                                    if !ans.note.isEmpty {
                                        Text("\"\(ans.note)\"")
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

    // MARK: - Live Goals & Agent Focus Board

    private var goalsBoard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Live Goals & Agent Focus Objectives")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(V2Theme.textPrimary)
                Text("Set what matters most right now. Saved directly to ~/.taskboard/memory/founder-goals.md and automatically read by all 11 agents during autonomous & overnight runs.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(V2Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(pillars, id: \.self) { p in
                        let sel = newGoalPillar == p
                        Button {
                            newGoalPillar = p
                        } label: {
                            Text(p)
                                .font(.system(size: 11.5, weight: sel ? .semibold : .medium))
                                .foregroundStyle(sel ? V2Theme.primaryForeground : V2Theme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(sel ? V2Theme.primaryFill : V2Theme.surfaceRaised, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                TextField("Objective (e.g. Ship 10 viral Higgsfield-style workflow pages for Northstar this month)", text: $newGoalTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                HStack(spacing: 10) {
                    TextField("Success metric or focus guardrail (optional)", text: $newGoalMetric)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(V2Theme.windowBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

                    V2PrimaryButton(
                        title: "Set Objective",
                        systemImage: "plus.circle.fill",
                        disabled: newGoalTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        founderStore.addGoal(pillar: newGoalPillar, title: newGoalTitle, metric: newGoalMetric)
                        learningStore.recordTasteLabXP(points: 30, headline: "Objective Broadcast!", subtitle: "[\(newGoalPillar)] live across all 11 agents")
                        newGoalTitle = ""
                        newGoalMetric = ""
                    }
                }
            }
            .padding(14)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            VStack(spacing: 8) {
                ForEach(founderStore.goals) { g in
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            founderStore.toggleGoal(g.id)
                        } label: {
                            Image(systemName: g.active ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17))
                                .foregroundStyle(g.active ? V2Theme.doneGreen : V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                V2StyledChip(
                                    text: g.pillar,
                                    tint: V2Theme.focusBlue,
                                    style: .outline
                                )
                                Text(g.active ? "Active Focus" : "Paused")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(g.active ? V2Theme.doneGreen : V2Theme.textTertiary)
                            }
                            Text(g.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(g.active ? V2Theme.textPrimary : V2Theme.textTertiary)
                            if !g.successMetric.isEmpty {
                                Text("Success signal: \(g.successMetric)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                        }
                        Spacer()
                        Button {
                            founderStore.deleteGoal(g.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 12))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(13)
                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }
        }
    }

    private var dnaPreviewSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Live Founder Thinking DNA & Active Goals")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                V2PrimaryButton(title: "Done", systemImage: "checkmark") { showDNASheet = false }
            }
            Divider()
            ScrollView {
                Text(founderStore.compiledGoalsMarkdown() + "\n---\n\n" + founderStore.compiledThinkingDNAMarkdown())
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(18)
        .frame(width: 680, height: 500)
    }

    private func syncSelection() {
        guard let ch = activeChallenge else {
            selectedOptionID = nil
            noteText = ""
            return
        }
        if let ex = founderStore.answers[ch.id] {
            selectedOptionID = ex.chosenOptionID
            noteText = ex.note
        } else {
            selectedOptionID = nil
            noteText = ""
        }
    }

    private func appendChip(_ chip: String) {
        let t = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { noteText = chip }
        else if !t.lowercased().contains(chip.lowercased()) { noteText = "\(t); \(chip)" }
    }
}
