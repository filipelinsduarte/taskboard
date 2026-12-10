#if os(macOS)
import AppKit
import Foundation
import Shared
import SwiftUI

/// Centered Settings pop-up window over the translucent gray modal backdrop.
/// Supports Appearance (Light/Dark/System + layout/density/labels), AI Usage (Claude/Codex/Gemini),
/// Connections (Notion/Gmail/Slack/Fireflies), and Agents & Sync.
@MainActor
struct V2SettingsModalOverlay: View {
    let model: V2Model
    var initialTab: V2SettingsTab = .connections
    var initialSection: V2ConnectionsSection? = nil
    let onClose: () -> Void

    @State private var escapeMonitor: Any?
    @State private var hasNestedSheet = false

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let totalHeight = proxy.size.height
            let cardWidth = min(880, max(640, totalWidth - 96))
            let cardHeight = min(670, max(500, totalHeight - 72))
            let shape = RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous)

            ZStack {
                V2Theme.modalBackdrop
                    .frame(width: totalWidth, height: totalHeight)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if hasNestedSheet { return }
                        if V2SwipeNavigator.isEditableTextInputFocused(in: NSApp.keyWindow) {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        } else {
                            onClose()
                        }
                    }

                V2ConnectionsSheet(
                    model: model,
                    initialTab: initialTab,
                    initialSection: initialSection,
                    onNestedSheetChanged: { active in
                        hasNestedSheet = active
                    },
                    onClose: onClose
                )
                .frame(width: cardWidth, height: cardHeight)
                .background(V2Theme.surface)
                .clipShape(shape)
                .overlay(shape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                .shadow(color: V2Theme.modalShadow, radius: 24, y: 10)
                .background {
                    Color.clear
                        .contentShape(shape)
                        .onTapGesture {}
                }
            }
            .frame(width: totalWidth, height: totalHeight)
        }
        .ignoresSafeArea()
        .onAppear {
            installEscapeMonitor()
        }
        .onDisappear {
            removeEscapeMonitor()
        }
    }

    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event } // Escape
            if hasNestedSheet || NSApp.keyWindow?.attachedSheet != nil {
                return event
            }
            if V2SwipeNavigator.isEditableTextInputFocused(in: NSApp.keyWindow) {
                NSApp.keyWindow?.makeFirstResponder(nil)
                return nil
            }
            onClose()
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }
}

@MainActor
struct V2ConnectionsSheet: View {
    let model: V2Model
    var initialTab: V2SettingsTab = .connections
    var initialSection: V2ConnectionsSection? = nil
    var onNestedSheetChanged: ((Bool) -> Void)? = nil
    let onClose: () -> Void

    // Theme & workspace preferences
    @AppStorage(V2ThemeMode.storageKey) private var themeRaw = V2ThemeMode.light.rawValue
    @AppStorage(V2CardDensity.storageKey) private var cardDensityRaw = V2CardDensity.compact.rawValue
    @AppStorage(V2CardLabelStyle.storageKey) private var labelStyleRaw = V2CardLabelStyle.outline.rawValue
    @AppStorage("taskBoardV2Presentation") private var presentationRaw = V2Presentation.board.rawValue
    @AppStorage("taskBoardV2AgentsPresentation") private var agentsPresentationRaw = V2AgentsPresentation.cards.rawValue
    @AppStorage("taskBoardV2SortField") private var sortFieldRaw = V2SortField.priority.rawValue
    @AppStorage("taskBoardV2SortDirection") private var sortDirectionRaw = V2SortDirection.descending.rawValue

    // Integrations & services state
    @AppStorage(GmailSender.connectedKey, store: GmailSender.preferences) private var storedGmailAccount: String?
    @AppStorage(OutlookSender.connectedKey, store: OutlookSender.preferences) private var storedOutlookAccount: String?
    @State private var selectedTab: V2SettingsTab = .connections
    @State private var selectedConnection: V2ConnectionsSection? = nil
    @State private var usageStore = V2SubscriptionUsageStore.shared
    @State private var showReconnectField = false
    @State private var tokenInput = ""
    @State private var savingToken = false
    @State private var tokenFeedback: String?
    @State private var tokenFeedbackIsError = false
    @State private var showGmailSettings = false
    @State private var outlookAuthMode: OutlookAuthMode = OutlookSender.shared.authMode
    @State private var outlookTenantInput: String = OutlookSender.shared.tenantID
    @State private var outlookClientInput: String = OutlookSender.shared.clientID
    @State private var outlookSecretInput: String = ""
    @State private var outlookBusy = false
    @State private var outlookFeedback: String?
    @State private var outlookFeedbackIsError = false
    @State private var showOutlookAdvanced = false
    @State private var showConnectSlackSheet = false
    @State private var slackAccounts = V2SlackAccounts.shared
    @State private var slackFeedback: String?
    @State private var fireflies = V2FirefliesService.shared
    @State private var showFirefliesKeyField = false
    @State private var firefliesKeyInput = ""
    @State private var savingFirefliesKey = false
    @State private var firefliesFeedback: String?
    @State private var firefliesFeedbackIsError = false
    @State private var healingBrainHost = false
    @State private var runningAutoDispatch = false
    @State private var dispatchFeedback: String?
    @State private var dispatchFeedbackIsError = false
    @State private var hasNotionKey: Bool = true
    @State private var copiedSpeedReport = false

    private var currentTheme: V2ThemeMode {
        V2ThemeMode(rawValue: themeRaw) ?? .light
    }

    private var cardDensity: V2CardDensity {
        V2CardDensity(rawValue: cardDensityRaw) ?? .compact
    }

    private var cardLabelStyle: V2CardLabelStyle {
        V2CardLabelStyle(rawValue: labelStyleRaw) ?? .outline
    }

    private var presentation: V2Presentation {
        V2Presentation(rawValue: presentationRaw) ?? .board
    }

    private var agentsPresentation: V2AgentsPresentation {
        V2AgentsPresentation(rawValue: agentsPresentationRaw) ?? .cards
    }

    private var sortField: V2SortField {
        V2SortField(rawValue: sortFieldRaw) ?? .priority
    }

    private var sortDirection: V2SortDirection {
        V2SortDirection(rawValue: sortDirectionRaw) ?? .descending
    }

    private var gmailAccount: String? {
        V2ConnectionsHelper.normalizedAccount(storedGmailAccount)
    }

    private var outlookAccount: String? {
        V2ConnectionsHelper.normalizedAccount(storedOutlookAccount)
    }

    private var notionLevel: V2ConnectionLevel {
        if !hasNotionKey { return .broken }
        return model.notionLevel
    }

    private var slackLevel: V2ConnectionLevel {
        let workspaces = slackAccounts.workspaces
        if workspaces.isEmpty { return .attention }
        let hasBroken = workspaces.contains { slackAccounts.health(for: $0.teamID)?.level == .broken }
        if hasBroken { return .broken }
        return workspaces.contains(where: { slackAccounts.isUsable($0) }) ? .ok : .broken
    }

    private var connectionSummary: (ok: Int, total: Int, worst: V2ConnectionLevel) {
        let levels: [V2ConnectionLevel] = [
            notionLevel,
            gmailAccount != nil ? .ok : .broken,
            outlookAccount != nil ? .ok : .attention,
            slackLevel,
            fireflies.level
        ]
        let ok = levels.filter { $0 == .ok }.count
        let worst: V2ConnectionLevel = levels.contains(.broken)
            ? .broken
            : (levels.contains(.attention) ? .attention : .ok)
        return (ok, levels.count, worst)
    }

    private var notionLevelLabel: String {
        switch notionLevel {
        case .ok: return "Connected"
        case .attention: return "Needs attention"
        case .broken: return "Disconnected"
        }
    }

    private var notionStatusHeadline: String {
        if !hasNotionKey {
            return "Can't read your Notion key on this Mac"
        }
        switch notionLevel {
        case .ok:
            if let lastSync = model.notionLastSync {
                return "Notion connected, last synced \(V2ConnectionsHelper.localShortTime(lastSync))"
            }
            return "Notion connected"
        case .attention, .broken:
            if V2ConnectionsHelper.hasNotionConnectionPrefix(model.notionStatus) {
                return "Can't read your Notion key on this Mac"
            }
            return "Notion didn't answer, will retry"
        }
    }

    private var lastSyncedText: String {
        if let lastSync = model.notionLastSync {
            return "Last synced \(V2ConnectionsHelper.localDateTime(lastSync))"
        }
        return "Not synced yet"
    }

    private var appVersionLabel: String {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "TaskBoard"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1"
        return "\(name) \(version)"
    }

    var body: some View {
        HStack(spacing: 0) {
            settingsRail
            Rectangle().fill(V2Theme.border).frame(width: 1)
            settingsContentColumn
        }
        .background(V2Theme.surface)
        .onAppear {
            applyInitialNavigation()
            model.refresh()
        }
        .task {
            async let n: Void = refreshNotionKeyPresence()
            async let s: Void = slackAccounts.refreshHealthIfNeeded()
            async let f: Void = fireflies.refreshStatusIfNeeded()
            _ = await (n, s, f)
        }
        .task(id: selectedTab) {
            if selectedTab == .usage {
                await usageStore.refreshIfNeeded()
            }
        }
        .onChange(of: initialTab) { _, _ in
            applyInitialNavigation()
        }
        .onChange(of: initialSection) { _, _ in
            applyInitialNavigation()
        }
        .onChange(of: selectedConnection) { _, _ in
            clearTransientFormState()
        }
        .onChange(of: selectedTab) { _, _ in
            clearTransientFormState()
        }
        .onDisappear {
            tokenInput = ""
            firefliesKeyInput = ""
            outlookSecretInput = ""
            onNestedSheetChanged?(false)
        }
        .onChange(of: showGmailSettings) { _, _ in
            onNestedSheetChanged?(showGmailSettings || showConnectSlackSheet)
        }
        .onChange(of: showConnectSlackSheet) { _, _ in
            onNestedSheetChanged?(showGmailSettings || showConnectSlackSheet)
        }
        .sheet(isPresented: $showGmailSettings) {
            V2GmailSettingsSheet {
                showGmailSettings = false
                model.refresh()
            }
        }
        .sheet(isPresented: $showConnectSlackSheet) {
            V2SlackConnectSheet(accounts: slackAccounts) { connectedTeamName in
                if let connectedTeamName {
                    slackFeedback = "Connected to \(connectedTeamName)"
                }
                showConnectSlackSheet = false
            }
        }
    }

    // MARK: - Left Navigation Rail

    private var settingsRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                Text("Settings")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 58)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(V2SettingsTab.allCases) { tab in
                    V2SettingsRailTabButton(
                        tab: tab,
                        isSelected: selectedTab == tab,
                        badgeText: railBadgeText(for: tab),
                        dotColor: railDotColor(for: tab)
                    ) {
                        withAnimation(V2Theme.snappy) {
                            selectedTab = tab
                            if tab == .connections {
                                selectedConnection = nil
                            }
                        }
                        if tab == .usage {
                            Task { await usageStore.refreshIfNeeded() }
                        }
                    }
                }
            }
            .padding(10)

            Spacer(minLength: 0)

            Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(appVersionLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V2Theme.textSecondary)
                Text("Theme: \(currentTheme.menuLabel)")
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .frame(width: 204)
        .background(V2Theme.surfaceSubtle)
    }

    private func railBadgeText(for tab: V2SettingsTab) -> String? {
        switch tab {
        case .connections:
            let s = connectionSummary
            return "\(s.ok)/\(s.total)"
        case .usage:
            if let snap = usageStore.snapshot, let primary = snap.codex.quotaWindows.first {
                return "\(Int(primary.usedPercent.rounded()))%"
            }
            return nil
        default:
            return nil
        }
    }

    private func railDotColor(for tab: V2SettingsTab) -> Color? {
        switch tab {
        case .connections:
            return connectionSummary.worst.color
        case .agentsSync:
            return model.agentRouting.level.color
        default:
            return nil
        }
    }

    // MARK: - Right Content Column

    private var settingsContentColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedTab.title)
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(V2Theme.textPrimary)
                    Text(selectedTab.subtitle)
                        .font(V2Theme.meta)
                        .foregroundStyle(V2Theme.textSecondary)
                }

                Spacer(minLength: 8)

                if selectedTab == .usage {
                    V2GhostButton(
                        title: usageStore.loading ? "Refreshing..." : "Refresh",
                        systemImage: "arrow.trianglehead.2.clockwise",
                        compact: true,
                        disabled: usageStore.loading
                    ) {
                        Task { await usageStore.refreshIfNeeded(force: true) }
                    }
                }

                V2IconCircleButton(
                    systemImage: "xmark",
                    size: 30,
                    iconSize: 12,
                    helpText: "Close settings (Esc)"
                ) {
                    onClose()
                }
            }
            .padding(.horizontal, 22)
            .frame(height: 58)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .appearance:
                            appearanceTabContent
                        case .usage:
                            usageTabContent
                        case .connections:
                            connectionsTabContent
                        case .agentsSync:
                            agentsSyncTabContent
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(V2Theme.surface)
                .clipped()
                .onAppear {
                    if let initialSection, selectedTab == .connections {
                        DispatchQueue.main.async {
                            withAnimation(V2Theme.snappy) {
                                proxy.scrollTo(initialSection, anchor: .top)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Tab 1: Appearance & Workspace Preferences

    @ViewBuilder
    private var appearanceTabContent: some View {
        // Compact Theme selector card (Light / Dark / System pills, no heavy dark mockups)
        connectionCard {
            settingsOptionRow(
                title: "Theme",
                caption: "Choose Light, Dark, or match your macOS System appearance"
            ) {
                HStack(spacing: 4) {
                    ForEach(V2ThemeMode.allCases) { mode in
                        let selected = currentTheme == mode
                        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                        Button {
                            withAnimation(V2Theme.snappy) {
                                themeRaw = mode.rawValue
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.iconName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(mode.menuLabel)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? V2Theme.primaryForeground : V2Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(selected ? V2Theme.primaryFill : V2Theme.surfaceSubtle, in: shape)
                            .overlay(
                                shape.strokeBorder(selected ? Color.clear : V2Theme.border, lineWidth: 1)
                            )
                            .contentShape(shape)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        // Layout & Cards card
        connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                Text("Layout & Cards")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            // Card density
            settingsOptionRow(
                title: "Card density",
                caption: cardDensity == .compact
                    ? "Tighter vertical spacing so more cards fit per column"
                    : "Extra breathing room inside every Kanban card"
            ) {
                HStack(spacing: 4) {
                    ForEach(V2CardDensity.allCases) { density in
                        settingsSegmentPill(
                            title: density.label,
                            selected: cardDensity == density
                        ) {
                            withAnimation(V2Theme.snappy) {
                                cardDensityRaw = density.rawValue
                            }
                        }
                    }
                }
            }

            Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

            // Card label style with live chip preview
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Card labels")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(V2Theme.textPrimary)
                        Text("How priority and status tags appear on task cards")
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    ForEach(V2CardLabelStyle.allCases) { style in
                        let selected = cardLabelStyle == style
                        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                        Button {
                            withAnimation(V2Theme.snappy) {
                                labelStyleRaw = style.rawValue
                            }
                        } label: {
                            VStack(spacing: 6) {
                                V2StyledChip(
                                    text: "High",
                                    tint: V2Theme.priorityColor(.high),
                                    style: style
                                )
                                Text(style.label)
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? V2Theme.textPrimary : V2Theme.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(selected ? V2Theme.surfaceRaised : V2Theme.surfaceSubtle, in: shape)
                            .overlay(
                                shape.strokeBorder(
                                    selected ? V2Theme.textPrimary.opacity(0.65) : V2Theme.border,
                                    lineWidth: selected ? 1.25 : 1
                                )
                            )
                            .contentShape(shape)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        // Default Views & Sorting card
        connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                Text("Default Views & Sorting")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            settingsOptionRow(
                title: "Tasks view",
                caption: "Switch between Kanban columns and compact table rows"
            ) {
                HStack(spacing: 4) {
                    ForEach(V2Presentation.allCases, id: \.self) { mode in
                        settingsSegmentPill(
                            title: mode.label,
                            selected: presentation == mode
                        ) {
                            withAnimation(V2Theme.snappy) {
                                presentationRaw = mode.rawValue
                            }
                        }
                    }
                }
            }

            Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

            settingsOptionRow(
                title: "Agents view",
                caption: "How agents are displayed in the All agents workspace"
            ) {
                HStack(spacing: 4) {
                    ForEach(V2AgentsPresentation.allCases, id: \.self) { mode in
                        settingsSegmentPill(
                            title: mode.label,
                            selected: agentsPresentation == mode
                        ) {
                            withAnimation(V2Theme.snappy) {
                                agentsPresentationRaw = mode.rawValue
                            }
                        }
                    }
                }
            }

            Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

            settingsOptionRow(
                title: "Default task sort",
                caption: sortField.directionHint(sortDirection)
            ) {
                HStack(spacing: 4) {
                    ForEach(V2SortField.allCases, id: \.self) { field in
                        settingsSegmentPill(
                            title: field.shortLabel,
                            selected: sortField == field
                        ) {
                            withAnimation(V2Theme.snappy) {
                                sortFieldRaw = field.rawValue
                            }
                        }
                    }
                    Button {
                        withAnimation(V2Theme.snappy) {
                            sortDirectionRaw = (sortDirection == .descending ? V2SortDirection.ascending : .descending).rawValue
                        }
                    } label: {
                        Image(systemName: sortDirection.systemImage)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .frame(width: 28, height: 26)
                            .background(V2Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Toggle sort direction (\(sortField.directionHint(sortDirection)))")
                }
            }
        }
    }

    // MARK: - Tab 2: AI Subscriptions & Usage (Claude, Codex, Gemini)

    @ViewBuilder
    private var usageTabContent: some View {
        if let snap = usageStore.snapshot {
            // Combined overview strip
            HStack(spacing: 10) {
                usageSummaryTile(
                    label: "Today (this Mac)",
                    value: V2SubscriptionUsageScanner.formatTokens(snap.totalTokensToday),
                    detail: "\(snap.totalTurnsToday) turns across 3 tools"
                )
                usageSummaryTile(
                    label: "Last 7 days",
                    value: V2SubscriptionUsageScanner.formatTokens(snap.totalTokens7d),
                    detail: "\(snap.totalSessions7d) sessions scanned"
                )
                usageSummaryTile(
                    label: "Updated",
                    value: V2ConnectionsHelper.localShortTime(snap.scannedAt),
                    detail: "Local logs + live Codex quota"
                )
            }

            ForEach(snap.providers) { providerSnap in
                providerUsageCard(providerSnap)
            }
        } else {
            connectionCard {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning local Claude, Codex, and Gemini (Antigravity) usage on this Mac...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                }
                .padding(.vertical, 12)
            }
        }
    }

    private func usageSummaryTile(label: String, value: String, detail: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textTertiary)
            Text(value)
                .font(.system(size: 18, weight: .semibold).monospacedDigit())
                .foregroundStyle(V2Theme.textPrimary)
            Text(detail)
                .font(V2Theme.micro)
                .foregroundStyle(V2Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surfaceSubtle, in: shape)
        .overlay(shape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private func providerUsageCard(_ snap: V2ProviderUsageSnapshot) -> some View {
        connectionCard {
            // Card header
            HStack(spacing: 9) {
                V2SourceIconView(snap.provider.sourceIcon, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        Text(snap.provider.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                        if let plan = snap.planBadge {
                            Text(plan)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(V2Theme.surfaceRaised, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        if snap.extraUsageEnabled {
                            Text("Extra usage on")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(V2Theme.doneGreen)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(V2Theme.doneGreen.opacity(0.08), in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.doneGreen.opacity(0.28), lineWidth: 1))
                        }
                    }
                    if let account = snap.accountLabel {
                        Text(account)
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textTertiary)
                            .textSelection(.enabled)
                    }
                }

                Spacer(minLength: 6)

                if let credits = snap.creditsBalance {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(V2Theme.focusBlue)
                        Text("\(V2SubscriptionUsageScanner.formatCredits(credits)) credits")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(V2Theme.textPrimary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(V2Theme.surfaceSubtle, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                } else if snap.creditsUnlimited {
                    Text("Unlimited credits")
                        .font(V2Theme.micro)
                        .foregroundStyle(V2Theme.doneGreen)
                }

                if let last = snap.lastActivityAt {
                    Text("Active \(V2ConnectionsHelper.localShortTime(last))")
                        .font(V2Theme.micro.monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }
            }

            // Live subscription quota bars (when reported by provider, e.g. Codex rate_limits)
            if !snap.quotaWindows.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(snap.quotaWindows) { window in
                        quotaBarRow(window)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(V2Theme.border, lineWidth: 1)
                )
            }

            // 5h / Today / 7-day token activity metrics
            HStack(spacing: 8) {
                providerMetricBox(
                    title: "Last 5 hours",
                    tokens: snap.tokens5h,
                    subtext: "\(snap.turns5h) turn\(snap.turns5h == 1 ? "" : "s")"
                )
                providerMetricBox(
                    title: "Today",
                    tokens: snap.tokensToday,
                    subtext: "\(snap.turnsToday) turn\(snap.turnsToday == 1 ? "" : "s") · \(snap.sessionsToday) session\(snap.sessionsToday == 1 ? "" : "s")"
                )
                providerMetricBox(
                    title: "Last 7 days",
                    tokens: snap.tokens7d,
                    subtext: "\(snap.turns7d) turns · \(snap.sessions7d) sessions"
                )
            }

            // Top models + cache hit ratio + quick dashboard button
            HStack(spacing: 8) {
                if !snap.topModels.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(snap.topModels, id: \.self) { modelName in
                            Text(modelName)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(V2Theme.surfaceSubtle, in: Capsule())
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                    }
                }

                if let cachePct = snap.cacheHitPercent7d {
                    Text("\(cachePct)% cache hit")
                        .font(V2Theme.micro.monospacedDigit())
                        .foregroundStyle(V2Theme.textTertiary)
                }

                Spacer(minLength: 6)

                if let url = snap.provider.dashboardURL {
                    V2GhostButton(
                        title: snap.provider.dashboardLabel,
                        systemImage: "arrow.up.right.square",
                        compact: true
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            if let footnote = snap.footnote {
                Text(footnote)
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func quotaBarRow(_ window: V2QuotaWindow) -> some View {
        let usedPct = Int(window.usedPercent.rounded())
        let remainingPct = Int(window.remainingPercent.rounded())
        let barColor: Color = {
            if window.usedPercent >= 85 { return V2Theme.dangerRed }
            if window.usedPercent >= 65 { return V2Theme.revisionOrange }
            return V2Theme.focusBlue
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(window.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                Text("\(usedPct)% used · \(remainingPct)% left")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(window.usedPercent >= 85 ? V2Theme.dangerRed : V2Theme.textPrimary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(V2Theme.surfaceRaised)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * window.clampedUsedFraction))
                }
            }
            .frame(height: 7)

            if let resetsAt = window.resetsAt {
                Text(V2SubscriptionUsageScanner.formatResetCountdown(resetsAt))
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
            }
        }
    }

    private func providerMetricBox(title: String, tokens: Int, subtext: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(V2Theme.textTertiary)
            Text(tokens > 0 ? "\(V2SubscriptionUsageScanner.formatTokens(tokens)) tok" : "0 tok")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(tokens > 0 ? V2Theme.textPrimary : V2Theme.textTertiary)
            Text(subtext)
                .font(.system(size: 10.5))
                .foregroundStyle(V2Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surfaceSubtle, in: shape)
        .overlay(shape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    // MARK: - Tab 3: Connections (Card Grid + Click-through Detail View)

    @ViewBuilder
    private var connectionsTabContent: some View {
        if let selectedConnection {
            HStack(spacing: 8) {
                V2GhostButton(
                    title: "All connections",
                    systemImage: "chevron.left",
                    compact: true
                ) {
                    withAnimation(V2Theme.snappy) {
                        self.selectedConnection = nil
                    }
                }
                Spacer()
            }

            switch selectedConnection {
            case .notion:
                notionCard
                    .id(V2ConnectionsSection.notion)
            case .gmail:
                gmailCard
                    .id(V2ConnectionsSection.gmail)
            case .outlook:
                outlookCard
                    .id(V2ConnectionsSection.outlook)
            case .slack:
                slackCard
                    .id(V2ConnectionsSection.slack)
            case .fireflies:
                firefliesCard
                    .id(V2ConnectionsSection.fireflies)
            case .agentRouting:
                agentRoutingCard
                    .id(V2ConnectionsSection.agentRouting)
            }
        } else {
            let summary = connectionSummary
            HStack(spacing: 12) {
                V2StatusDot(color: summary.worst.color, size: 7)
                Text("\(summary.ok) of \(summary.total) integrations connected")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                V2GhostButton(
                    title: model.syncing ? "Syncing..." : "Sync all now",
                    systemImage: "arrow.trianglehead.2.clockwise",
                    compact: true,
                    disabled: model.syncing
                ) {
                    model.syncNow()
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(V2Theme.border, lineWidth: 1)
            )

            let columns = [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ]

            LazyVGrid(columns: columns, spacing: 10) {
                // Notion card
                V2ConnectionGridCard(
                    title: "Notion",
                    subtitle: notionCardSummary,
                    level: notionLevel,
                    badgeLabel: notionLevelLabel,
                    detailHint: model.pendingWrites > 0 ? "\(model.pendingWrites) waiting to save" : "Tasks & comments sync",
                    icon: {
                        V2SourceIconView(.notion, size: 20)
                    },
                    action: {
                        withAnimation(V2Theme.snappy) {
                            selectedConnection = .notion
                        }
                    }
                )

                // Gmail card
                V2ConnectionGridCard(
                    title: "Gmail",
                    subtitle: gmailAccount ?? "Connect your Google account to send approved email drafts",
                    level: gmailAccount != nil ? .ok : .broken,
                    badgeLabel: gmailAccount != nil ? "Connected" : "Not connected",
                    detailHint: gmailAccount ?? "OAuth Desktop JSON",
                    icon: {
                        V2SourceIconView(.gmail, size: 20)
                    },
                    action: {
                        withAnimation(V2Theme.snappy) {
                            selectedConnection = .gmail
                        }
                    }
                )

                // Outlook (Microsoft 365) card
                V2ConnectionGridCard(
                    title: "Outlook (Microsoft 365)",
                    subtitle: outlookAccount ?? "Connect Microsoft 365 or Outlook.com for inbox & sending",
                    level: outlookAccount != nil ? .ok : .attention,
                    badgeLabel: outlookAccount != nil ? "Connected" : "Not connected",
                    detailHint: outlookAccount ?? "Microsoft Graph OAuth",
                    icon: {
                        Image(systemName: "envelope.badge.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Color(red: 0.06, green: 0.45, blue: 0.84))
                    },
                    action: {
                        withAnimation(V2Theme.snappy) {
                            selectedConnection = .outlook
                        }
                    }
                )

                // Slack card
                V2ConnectionGridCard(
                    title: "Slack",
                    subtitle: slackCardSummary,
                    level: slackLevel,
                    badgeLabel: slackAccounts.workspaces.isEmpty
                        ? "Not connected"
                        : "\(slackAccounts.workspaces.count) workspace\(slackAccounts.workspaces.count == 1 ? "" : "s")",
                    detailHint: model.slackWebhookConfigured ? "Direct DMs + status updates" : "Direct Slack sending",
                    icon: {
                        V2SourceIconView(.slack, size: 20)
                    },
                    action: {
                        withAnimation(V2Theme.snappy) {
                            selectedConnection = .slack
                        }
                    }
                )

                // Fireflies card
                V2ConnectionGridCard(
                    title: "Fireflies",
                    subtitle: firefliesCardSummary,
                    level: fireflies.level,
                    badgeLabel: fireflies.isConnected ? "Direct API" : (fireflies.hasStoredKey ? "Check key" : "Not connected"),
                    detailHint: fireflies.isConnected ? "\(fireflies.recentCalls.count) recent calls synced" : "Meeting transcripts",
                    icon: {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color(red: 0.44, green: 0.30, blue: 0.90))
                    },
                    action: {
                        withAnimation(V2Theme.snappy) {
                            selectedConnection = .fireflies
                        }
                    }
                )
            }
        }
    }

    private var notionCardSummary: String {
        if !hasNotionKey { return "Notion access key not found on this Mac" }
        if let lastSync = model.notionLastSync {
            return "Last synced \(V2ConnectionsHelper.localShortTime(lastSync))"
        }
        return "Connected to Notion Commitments"
    }

    private var slackCardSummary: String {
        let names = slackAccounts.workspaces.map(\.teamName)
        if names.isEmpty { return "Connect workspaces to send Slack drafts as you" }
        if names.count <= 2 { return names.joined(separator: ", ") }
        return "\(names.prefix(2).joined(separator: ", ")) +\(names.count - 2) more"
    }

    private var firefliesCardSummary: String {
        if fireflies.isConnected {
            return fireflies.accountEmail ?? fireflies.accountName ?? "Connected directly via GraphQL API"
        }
        return "Connect API key to pull call transcripts directly"
    }

    // MARK: - Tab 4: Agents & Sync

    @ViewBuilder
    private var agentsSyncTabContent: some View {
        agentRoutingCard
            .id(V2ConnectionsSection.agentRouting)

        // Sync & Diagnostics card
        connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "arrow.trianglehead.2.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                    .frame(width: 16, height: 16)
                Text("Sync & Diagnostics")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                Text(lastSyncedText)
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
            }

            HStack(spacing: 8) {
                V2SecondaryButton(
                    title: model.syncing ? "Syncing..." : "Sync Notion now",
                    systemImage: "arrow.trianglehead.2.clockwise",
                    compact: true,
                    disabled: model.syncing
                ) {
                    model.syncNow()
                }

                V2GhostButton(
                    title: copiedSpeedReport ? "Copied report" : "Copy speed report",
                    systemImage: copiedSpeedReport ? "checkmark" : "doc.on.doc",
                    compact: true
                ) {
                    let summary = V2Perf.shared.summaryText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                    copiedSpeedReport = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedSpeedReport = false
                    }
                }
            }
        }

        // Keyboard shortcuts reference
        connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                    .frame(width: 16, height: 16)
                Text("Keyboard Shortcuts")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            VStack(spacing: 6) {
                shortcutRow("Open Settings", keys: "⌘ ,")
                shortcutRow("Ask Chief of Staff", keys: "⌘ K")
                shortcutRow("Toggle sidebar", keys: "⌃ ⌘ S")
                shortcutRow("Open selected task", keys: "Enter")
                shortcutRow("Mark selected task done", keys: "⌘ D")
                shortcutRow("Next / previous task in modal", keys: "← / →")
                shortcutRow("Close pop-up modal", keys: "Esc")
            }
        }
    }

    private func shortcutRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(V2Theme.textSecondary)
            Spacer()
            Text(keys)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(V2Theme.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(V2Theme.border, lineWidth: 1)
                )
        }
        .padding(.vertical, 1)
    }

    // MARK: - Appearance Helpers

    private func settingsOptionRow<Control: View>(
        title: String,
        caption: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                Text(caption)
                    .font(V2Theme.micro)
                    .foregroundStyle(V2Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            control()
        }
    }

    private func settingsSegmentPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? V2Theme.primaryForeground : V2Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(selected ? V2Theme.primaryFill : V2Theme.surfaceSubtle, in: shape)
                .overlay(
                    shape.strokeBorder(selected ? Color.clear : V2Theme.border, lineWidth: 1)
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Notion Card

    private var notionCard: some View {
        connectionCard {
            HStack(spacing: 8) {
                V2SourceIconView(.notion, size: 16)
                Text("Notion")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: notionLevel, label: notionLevelLabel)
            }

            HStack(alignment: .top, spacing: 8) {
                V2StatusDot(color: notionLevel.color, size: 7)
                    .padding(.top, 5)
                Text(notionStatusHeadline)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(V2Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                Text(lastSyncedText)
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
                Text("Waiting to save: \(model.pendingWrites)")
                    .font(V2Theme.meta.monospacedDigit())
                    .foregroundStyle(model.pendingWrites > 0 ? V2Theme.revisionOrange : V2Theme.textSecondary)
                Spacer(minLength: 0)
            }

            if notionLevel == .attention || notionLevel == .broken {
                Text("If tasks show up but your changes don't save, Notion needs comment permissions turned on. Open Notion Settings -> Connections -> TaskOS, enable Read comments and Insert comments, save, then tap Sync again.")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(V2Theme.border, lineWidth: 1)
                    )
            }

            HStack(spacing: 8) {
                V2GhostButton(
                    title: "Open Notion settings",
                    systemImage: "arrow.up.right.square",
                    compact: true
                ) {
                    if let url = URL(string: "https://www.notion.so/profile/integrations") {
                        NSWorkspace.shared.open(url)
                    }
                }

                V2GhostButton(
                    title: model.syncing ? "Syncing..." : "Sync again",
                    systemImage: "arrow.trianglehead.2.clockwise",
                    compact: true,
                    disabled: model.syncing
                ) {
                    model.syncNow()
                }

                V2SecondaryButton(
                    title: showReconnectField ? "Hide key" : "Reconnect",
                    systemImage: showReconnectField ? nil : "key",
                    compact: true
                ) {
                    withAnimation(V2Theme.snappy) {
                        showReconnectField.toggle()
                        if !showReconnectField {
                            tokenInput = ""
                        }
                    }
                }
            }

            if showReconnectField {
                HStack(spacing: 8) {
                    SecureField("Notion access key", text: $tokenInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .disabled(savingToken)
                        .onSubmit {
                            saveNotionToken()
                        }

                    V2SecondaryButton(
                        title: savingToken ? "Saving..." : "Save",
                        compact: true,
                        disabled: savingToken || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        saveNotionToken()
                    }
                }
                .padding(.top, 2)
            }

            if let tokenFeedback {
                Text(tokenFeedback)
                    .font(V2Theme.meta)
                    .foregroundStyle(tokenFeedbackIsError ? V2Theme.dangerRed : V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Gmail Card

    private var gmailCard: some View {
        let level: V2ConnectionLevel = gmailAccount != nil ? .ok : .broken

        return connectionCard {
            HStack(spacing: 8) {
                V2SourceIconView(.gmail, size: 16)
                Text("Gmail")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: level, label: gmailAccount != nil ? "Connected" : "Not connected")
            }

            HStack(spacing: 8) {
                V2StatusDot(color: level.color, size: 7)
                if let account = gmailAccount {
                    Text("Connected as \(account)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                } else {
                    Text("Not connected")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.dangerRed)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                V2SecondaryButton(
                    title: gmailAccount != nil ? "Reconnect" : "Connect Gmail",
                    systemImage: "envelope.badge",
                    compact: true
                ) {
                    showGmailSettings = true
                }
            }
        }
    }

    // MARK: - Outlook (Microsoft 365) Card

    private var outlookCard: some View {
        let connected = outlookAccount != nil
        let level: V2ConnectionLevel = connected ? .ok : .attention

        return connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "envelope.badge.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.06, green: 0.45, blue: 0.84))
                Text("Outlook (Microsoft 365)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: level, label: connected ? "Connected" : "Not connected")
            }

            HStack(spacing: 8) {
                V2StatusDot(color: level.color, size: 7)
                if let account = outlookAccount {
                    Text("Connected as \(account) (read, direct send, and Brain host agents)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .textSelection(.enabled)
                } else {
                    Text("Sign in with any Microsoft 365 or Outlook.com account to read inbox context and send replies straight from TaskBoard.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                V2PrimaryButton(
                    title: outlookBusy ? "Waiting for Microsoft..." : (connected ? "Reconnect Outlook" : "Connect Outlook"),
                    systemImage: "person.badge.key.fill",
                    disabled: outlookBusy
                ) {
                    connectOutlook()
                }

                if connected {
                    V2SecondaryButton(
                        title: "Test",
                        systemImage: "checkmark.shield",
                        compact: true,
                        disabled: outlookBusy
                    ) {
                        testOutlookConnection()
                    }
                }

                V2GhostButton(
                    title: showOutlookAdvanced ? "Hide advanced" : "Advanced",
                    compact: true
                ) {
                    withAnimation(V2Theme.snappy) {
                        showOutlookAdvanced.toggle()
                    }
                }

                if connected {
                    Spacer(minLength: 0)
                    V2GhostButton(
                        title: "Disconnect",
                        compact: true,
                        disabled: outlookBusy
                    ) {
                        disconnectOutlook()
                    }
                }
            }

            if showOutlookAdvanced {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Auth mode")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 72, alignment: .leading)
                        ForEach(OutlookAuthMode.allCases) { mode in
                            settingsSegmentPill(title: mode.label, selected: outlookAuthMode == mode) {
                                outlookAuthMode = mode
                            }
                        }
                        Spacer(minLength: 0)
                        V2GhostButton(title: "Reset default", compact: true) {
                            outlookAuthMode = .publicPKCE
                            outlookTenantInput = OutlookIdentity.defaultTenantID
                            outlookClientInput = OutlookIdentity.defaultClientID
                            outlookSecretInput = ""
                        }
                    }

                    if outlookAuthMode == .clientSecret {
                        SecureField(
                            OutlookSender.shared.hasStoredClientSecret
                                ? "New Azure Client Secret (leave blank to reuse saved)"
                                : "Paste Azure Client Secret value",
                            text: $outlookSecretInput
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .disabled(outlookBusy)
                    }

                    HStack(spacing: 8) {
                        Text("Tenant")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 72, alignment: .leading)
                        TextField("common", text: $outlookTenantInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .disabled(outlookBusy)
                    }

                    HStack(spacing: 8) {
                        Text("Client ID")
                            .font(V2Theme.meta)
                            .foregroundStyle(V2Theme.textTertiary)
                            .frame(width: 72, alignment: .leading)
                        TextField("Azure App (Client) ID", text: $outlookClientInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .disabled(outlookBusy)
                    }
                }
                .padding(10)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(V2Theme.border, lineWidth: 1)
                )
            }

            if let outlookFeedback {
                Text(outlookFeedback)
                    .font(V2Theme.meta)
                    .foregroundStyle(outlookFeedbackIsError ? V2Theme.dangerRed : V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func connectOutlook() {
        guard !outlookBusy else { return }
        outlookBusy = true
        outlookFeedback = nil
        outlookFeedbackIsError = false
        let tenant = outlookTenantInput
        let client = outlookClientInput
        let mode = outlookAuthMode
        let secret = outlookSecretInput
        Task { @MainActor in
            defer { outlookBusy = false }
            do {
                let connectedEmail = try await OutlookSender.shared.connect(
                    tenantID: tenant,
                    clientID: client,
                    authMode: mode,
                    clientSecret: secret.isEmpty ? nil : secret
                )
                outlookSecretInput = ""
                outlookFeedback = "Connected to \(connectedEmail) and synced read-only access to Brain host."
                outlookFeedbackIsError = false
                model.refresh()
                Task { _ = await V2ActivityReconciler.shared.exportSentAndReconcile(triggerBoardRefresh: false) }
            } catch {
                outlookFeedback = V2PlainText.friendlyError(error)
                outlookFeedbackIsError = true
            }
        }
    }

    private func testOutlookConnection() {
        guard !outlookBusy else { return }
        outlookBusy = true
        outlookFeedback = nil
        outlookFeedbackIsError = false
        Task { @MainActor in
            defer { outlookBusy = false }
            do {
                let email = try await OutlookSender.shared.testConnection()
                outlookFeedback = "Verified live Microsoft Graph connection for \(email)."
                outlookFeedbackIsError = false
            } catch {
                outlookFeedback = V2PlainText.friendlyError(error)
                outlookFeedbackIsError = true
            }
        }
    }

    private func disconnectOutlook() {
        do {
            try OutlookSender.shared.disconnect()
            outlookSecretInput = ""
            outlookFeedback = "Disconnected Outlook."
            outlookFeedbackIsError = false
            model.refresh()
        } catch {
            outlookFeedback = V2PlainText.friendlyError(error)
            outlookFeedbackIsError = true
        }
    }

    // MARK: - Slack Card

    private var slackCard: some View {
        let connectedCount = slackAccounts.workspaces.count
        let hasBroken = slackAccounts.workspaces.contains { ws in
            slackAccounts.health(for: ws.teamID)?.level == .broken
        }
        let overallLevel: V2ConnectionLevel = {
            if hasBroken { return .broken }
            return connectedCount > 0 ? .ok : .attention
        }()
        let overallLabel: String = {
            if hasBroken { return "Check connection" }
            if connectedCount > 0 { return "\(connectedCount) connected" }
            return "Not connected"
        }()

        var matchedTeamIDs = Set<String>()
        var rows: [(id: String, name: String, connected: V2SlackWorkspaceRecord?)] = []
        for known in V2SlackAccounts.knownWorkspaces {
            if let match = slackAccounts.matchConnectedWorkspace(hint: known.displayName) {
                matchedTeamIDs.insert(match.teamID)
                rows.append((id: match.teamID, name: match.teamName, connected: match))
            } else {
                rows.append((id: known.id, name: known.displayName, connected: nil))
            }
        }
        for extra in slackAccounts.workspaces where !matchedTeamIDs.contains(extra.teamID) {
            rows.append((id: extra.teamID, name: extra.teamName, connected: extra))
        }

        return connectionCard {
            HStack(spacing: 8) {
                V2SourceIconView(.slack, size: 16)
                Text("Slack")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: overallLevel, label: overallLabel)
            }

            Text("Link each Slack workspace to send Slack drafts straight from TaskBoard as you. Your credentials stay safely on this Mac.")
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textSecondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows, id: \.id) { row in
                    HStack(spacing: 8) {
                        if let ws = row.connected {
                            let health = slackAccounts.health(for: ws.teamID)
                            let dotLevel = health?.level ?? .ok
                            V2StatusDot(color: dotLevel.color, size: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ws.teamName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textPrimary)
                                Text(V2PlainText.humanize(health?.detail ?? "Connected as @\(ws.userName)"))
                                    .font(V2Theme.micro)
                                    .foregroundStyle(dotLevel == .broken ? V2Theme.dangerRed : V2Theme.textTertiary)
                            }
                            Spacer()
                            V2GhostButton(title: "Disconnect", compact: true) {
                                slackAccounts.disconnect(teamID: ws.teamID)
                            }
                        } else {
                            V2StatusDot(color: V2ConnectionLevel.attention.color, size: 7)
                            Text(row.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                            Spacer()
                            Text("Not connected")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            HStack(spacing: 8) {
                V2SecondaryButton(
                    title: "Connect workspace",
                    systemImage: "plus.circle",
                    compact: true
                ) {
                    showConnectSlackSheet = true
                }

                if !slackAccounts.workspaces.isEmpty {
                    V2GhostButton(
                        title: slackAccounts.checkingHealth ? "Checking..." : "Check connections",
                        systemImage: "arrow.trianglehead.2.clockwise",
                        compact: true,
                        disabled: slackAccounts.checkingHealth
                    ) {
                        Task {
                            await slackAccounts.refreshHealthIfNeeded(force: true)
                        }
                    }
                }
            }

            if let slackFeedback {
                Text(slackFeedback)
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

            HStack(spacing: 7) {
                V2StatusDot(
                    color: model.slackWebhookConfigured ? V2Theme.doneGreen : V2Theme.textTertiary,
                    size: 6
                )
                Text("Agent status updates in Slack")
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.textSecondary)
                Spacer()
                Text(model.slackWebhookConfigured ? "Connected" : "Not set up")
                    .font(V2Theme.meta)
                    .foregroundStyle(model.slackWebhookConfigured ? V2Theme.doneGreen : V2Theme.textTertiary)
            }
        }
    }

    // MARK: - Fireflies Card (Direct GraphQL API)

    private var firefliesCard: some View {
        let level = fireflies.level
        let badgeLabel: String = {
            if fireflies.isConnected { return "Direct API" }
            if fireflies.hasStoredKey { return "Check key" }
            return "Not connected"
        }()

        return connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.44, green: 0.30, blue: 0.90))
                    .frame(width: 16, height: 16)
                Text("Fireflies")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: level, label: badgeLabel)
            }

            HStack(alignment: .top, spacing: 8) {
                V2StatusDot(color: level.color, size: 7)
                    .padding(.top, 5)
                if fireflies.isConnected {
                    let who = fireflies.accountEmail ?? fireflies.accountName ?? "Connected"
                    Text("Connected directly via Fireflies API (\(who)). Recent calls: \(fireflies.recentCalls.count).")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Connect your Fireflies API key so TaskBoard reads call transcripts directly and auto-creates tasks without going through TaskBoard Brain.")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(V2Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !fireflies.recentCalls.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(fireflies.recentCalls.prefix(3)) { call in
                        HStack(spacing: 6) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(call.title)
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let date = call.date {
                                Text(V2ConnectionsHelper.localDateTime(date))
                                    .font(V2Theme.micro.monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 8) {
                if fireflies.isConnected {
                    V2PrimaryButton(
                        title: fireflies.syncing ? "Syncing calls..." : "Sync calls & run agents",
                        systemImage: "arrow.trianglehead.2.clockwise",
                        disabled: fireflies.syncing
                    ) {
                        Task {
                            await fireflies.syncCallsAndDispatchNow(dispatchAgents: true) {
                                model.syncNow()
                            }
                        }
                    }
                }

                V2SecondaryButton(
                    title: showFirefliesKeyField ? "Hide key" : (fireflies.isConnected ? "Update API key" : "Connect Fireflies"),
                    systemImage: showFirefliesKeyField ? nil : "key",
                    compact: true
                ) {
                    withAnimation(V2Theme.snappy) {
                        showFirefliesKeyField.toggle()
                        if !showFirefliesKeyField { firefliesKeyInput = "" }
                    }
                }

                if fireflies.hasStoredKey {
                    V2GhostButton(title: "Disconnect", compact: true) {
                        fireflies.disconnect()
                        firefliesFeedback = "Disconnected Fireflies."
                        firefliesFeedbackIsError = false
                    }
                }
            }

            if showFirefliesKeyField {
                HStack(spacing: 8) {
                    SecureField("Paste Fireflies API key", text: $firefliesKeyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .disabled(savingFirefliesKey)
                        .onSubmit {
                            saveFirefliesKey()
                        }

                    V2SecondaryButton(
                        title: savingFirefliesKey ? "Checking..." : "Save",
                        compact: true,
                        disabled: savingFirefliesKey || firefliesKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        saveFirefliesKey()
                    }
                }
                .padding(.top, 2)
            }

            if let msg = firefliesFeedback ?? fireflies.lastSyncSummary ?? fireflies.errorMessage {
                let isErr: Bool = {
                    if firefliesFeedback != nil { return firefliesFeedbackIsError }
                    if fireflies.lastSyncSummary != nil { return false }
                    return fireflies.errorMessage != nil
                }()
                Text(msg)
                    .font(V2Theme.meta)
                    .foregroundStyle(isErr ? V2Theme.dangerRed : V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveFirefliesKey() {
        let value = firefliesKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !savingFirefliesKey else { return }
        savingFirefliesKey = true
        firefliesFeedback = nil
        firefliesFeedbackIsError = false

        Task {
            defer {
                firefliesKeyInput = ""
                savingFirefliesKey = false
            }
            do {
                try await fireflies.saveAPIKey(value)
                showFirefliesKeyField = false
                firefliesFeedback = "Fireflies connected directly."
                firefliesFeedbackIsError = false
            } catch {
                firefliesFeedback = error.localizedDescription
                firefliesFeedbackIsError = true
            }
        }
    }

    // MARK: - Agents Card

    private var agentRoutingCard: some View {
        let routing = model.agentRouting

        return connectionCard {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
                    .frame(width: 16, height: 16)
                Text("Agents & Auto-Dispatch")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
                statusBadge(level: routing.level, label: routing.isReady ? "Ready" : "Needs setup")
            }

            Text(routing.sheetDetail)
                .font(V2Theme.meta)
                .foregroundStyle(routing.isReady ? V2Theme.textSecondary : V2Theme.dangerRed)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

            Text("Autonomous Autopilot runs in the background every 3 minutes: new tasks from email, Slack, Microsoft Teams, call transcripts, or custom connectors are picked up automatically, executed safely (drafts-only), and placed in Agent review.")
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textSecondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                V2SecondaryButton(
                    title: healingBrainHost ? "Checking..." : "Test & heal Brain host",
                    systemImage: "bolt.horizontal.circle",
                    compact: true,
                    disabled: healingBrainHost || runningAutoDispatch
                ) {
                    healBrainHostConnection()
                }
                V2SecondaryButton(
                    title: runningAutoDispatch ? "Running sweep..." : "Run auto-dispatch now",
                    systemImage: "play.fill",
                    compact: true,
                    disabled: healingBrainHost || runningAutoDispatch
                ) {
                    runAutoDispatchNow()
                }
            }

            if let dispatchFeedback {
                Text(dispatchFeedback)
                    .font(V2Theme.meta)
                    .foregroundStyle(dispatchFeedbackIsError ? V2Theme.revisionOrange : V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func applyInitialNavigation() {
        if let initialSection {
            if initialSection == .agentRouting {
                selectedTab = .agentsSync
                selectedConnection = nil
            } else {
                selectedTab = .connections
                selectedConnection = initialSection
            }
        } else {
            selectedTab = initialTab
            selectedConnection = nil
        }
    }

    private func clearTransientFormState() {
        showReconnectField = false
        tokenInput = ""
        tokenFeedback = nil
        tokenFeedbackIsError = false
        showFirefliesKeyField = false
        firefliesKeyInput = ""
        firefliesFeedback = nil
        firefliesFeedbackIsError = false
        slackFeedback = nil
        dispatchFeedback = nil
        dispatchFeedbackIsError = false
    }

    private func healBrainHostConnection() {
        guard !healingBrainHost && !runningAutoDispatch else { return }
        healingBrainHost = true
        dispatchFeedback = nil
        dispatchFeedbackIsError = false
        Task {
            defer { healingBrainHost = false }
            let report = await model.liveSessions.healAndProbeNow()
            if report.reachable {
                dispatchFeedback = "Brain host online via \(report.routeUsed) (\(report.latencyMs) ms)."
                dispatchFeedbackIsError = false
            } else {
                dispatchFeedback = "Brain host unreachable: \(report.detail)"
                dispatchFeedbackIsError = true
            }
        }
    }

    private func runAutoDispatchNow() {
        guard !healingBrainHost && !runningAutoDispatch else { return }
        runningAutoDispatch = true
        dispatchFeedback = nil
        dispatchFeedbackIsError = false
        Task {
            defer { runningAutoDispatch = false }
            await fireflies.syncCallsAndDispatchNow(dispatchAgents: true) {
                model.syncNow()
            }
            if let err = fireflies.errorMessage, !err.isEmpty {
                dispatchFeedback = err
                dispatchFeedbackIsError = true
            } else {
                dispatchFeedback = fireflies.lastSyncSummary ?? "Autonomous dispatch check finished."
                dispatchFeedbackIsError = false
            }
        }
    }

    // MARK: - Helpers

    private func connectionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func statusBadge(level: V2ConnectionLevel, label: String) -> some View {
        HStack(spacing: 5) {
            V2StatusDot(color: level.color, size: 6)
            Text(label)
                .font(V2Theme.micro)
                .foregroundStyle(level == .ok ? V2Theme.textSecondary : level.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.clear, in: Capsule())
        .overlay(Capsule().strokeBorder(level.color.opacity(0.34), lineWidth: 1))
    }

    private func refreshNotionKeyPresence() async {
        let found = await Task.detached(priority: .utility) {
            V2Keychain.read(
                service: V2Keychain.notionService,
                account: V2Keychain.notionAccount
            ) != nil
        }.value
        hasNotionKey = found
    }

    private func saveNotionToken() {
        let value = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !savingToken else { return }
        savingToken = true
        tokenFeedback = nil
        tokenFeedbackIsError = false

        Task {
            defer {
                tokenInput = ""
                savingToken = false
            }
            do {
                try await Task.detached(priority: .utility) {
                    try V2Keychain.save(
                        service: V2Keychain.notionService,
                        account: V2Keychain.notionAccount,
                        value: value
                    )
                }.value
                await V2RevisionService.shared.clearCachedToken()
                hasNotionKey = true
                tokenFeedback = "Saved. Syncing..."
                tokenFeedbackIsError = false
                model.syncNow()
            } catch {
                tokenFeedback = "Couldn't save your Notion key. Please try again."
                tokenFeedbackIsError = true
            }
        }
    }
}

// MARK: - Settings Rail Tab Button

private struct V2SettingsRailTabButton: View {
    let tab: V2SettingsTab
    let isSelected: Bool
    var badgeText: String? = nil
    var dotColor: Color? = nil
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .frame(width: 16)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if let dotColor {
                    V2StatusDot(color: dotColor, size: 6)
                }

                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? V2Theme.textPrimary : V2Theme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                isSelected ? V2Theme.surfaceRaised : (hovered ? V2Theme.borderSubtle : Color.clear),
                in: shape
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

// MARK: - Clickable Integration Grid Card

private struct V2ConnectionGridCard<Icon: View>: View {
    let title: String
    let subtitle: String
    let level: V2ConnectionLevel
    let badgeLabel: String
    let detailHint: String
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(V2Theme.surfaceSubtle)
                            .frame(width: 30, height: 30)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                            )
                        icon()
                            .scaleEffect(0.84)
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)

                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 4) {
                        V2StatusDot(color: level.color, size: 5.5)
                        Text(badgeLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(level == .ok ? V2Theme.textSecondary : level.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(level.color.opacity(0.34), lineWidth: 1))
                    .fixedSize()
                }

                Rectangle().fill(V2Theme.borderSubtle).frame(height: 1)

                HStack(spacing: 6) {
                    Text(detailHint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 2.5) {
                        Text("Details")
                            .font(.system(size: 10.5, weight: .medium))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    hovered ? V2Theme.borderStrong : V2Theme.border,
                    lineWidth: 1
                )
            )
            .shadow(
                color: hovered ? V2Theme.cardHoverShadow : V2Theme.cardShadow,
                radius: hovered ? 10 : 3,
                y: hovered ? 4 : 1
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

@MainActor
private struct V2SlackConnectSheet: View {
    let accounts: V2SlackAccounts
    let onClose: (String?) -> Void

    @State private var tokenInput = ""
    @State private var validating = false
    @State private var errorMessage: String?
    @State private var successMessage: String?

    private static let oauthURLString = "https://api.slack.com/apps"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                V2SourceIconView(.slack, size: 16)
                Text("Connect Slack workspace")
                    .font(V2Theme.titleLarge)
                    .foregroundStyle(V2Theme.textPrimary)
                Spacer()
            }

            Text("Get it at https://app.slack.com/app-settings/T01EXAMPLE1/A01EXAMPLE1/oauth (copy the User OAuth Token) and paste it here.")
                .font(V2Theme.meta)
                .foregroundStyle(V2Theme.textSecondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))

            SecureField("Paste your Slack User OAuth Token (xoxp-...)", text: $tokenInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12.5))
                .disabled(validating)
                .onSubmit {
                    connect()
                }

            if let successMessage, !successMessage.isEmpty {
                Text(successMessage)
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.doneGreen)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(V2PlainText.humanize(errorMessage))
                    .font(V2Theme.meta)
                    .foregroundStyle(V2Theme.dangerRed)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                V2GhostButton(title: "Open Slack OAuth page", systemImage: "arrow.up.right.square", compact: true) {
                    if let url = URL(string: Self.oauthURLString) {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                V2SecondaryButton(title: "Cancel", disabled: validating) {
                    tokenInput = ""
                    onClose(nil)
                }
                .keyboardShortcut(.cancelAction)

                V2PrimaryButton(
                    title: validating ? "Checking..." : "Connect",
                    disabled: validating || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    connect()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(V2Theme.sidebarBackground)
        .onDisappear {
            tokenInput = ""
        }
    }

    private func connect() {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !validating else { return }
        validating = true
        errorMessage = nil
        successMessage = nil

        Task {
            defer { validating = false }
            do {
                let connected = try await accounts.connect(token: token)
                tokenInput = ""
                if connected.hasChatWrite {
                    successMessage = "Connected to \(connected.record.teamName) - ready to send"
                    try? await Task.sleep(for: .milliseconds(700))
                    onClose(connected.record.teamName)
                } else {
                    errorMessage = "Connected to \(connected.record.teamName), but this Slack app is missing permission to post messages. Add chat:write in Slack OAuth settings, reinstall the app, and paste the new token."
                }
            } catch {
                errorMessage = V2PlainText.friendlyError(error)
            }
        }
    }
}
#endif
