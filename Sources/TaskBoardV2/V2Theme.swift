#if os(macOS)
import AppKit
import Shared
import SwiftUI

enum V2ThemeMode: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    static let storageKey = "taskBoardV2Theme"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "Auto"
        }
    }

    var menuLabel: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    var iconName: String {
        switch self {
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system: return nil
        }
    }
}

enum V2SidebarLayoutMode: String, CaseIterable, Identifiable {
    case rail
    case classic

    static let storageKey = "taskBoardPreviewSidebarLayout"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rail: return "Icon rail"
        case .classic: return "Classic"
        }
    }

    var note: String {
        switch self {
        case .rail: return "Narrow workspace rail with views beside it"
        case .classic: return "Workspace switcher dropdown and views"
        }
    }
}

enum V2CardDensity: String, CaseIterable, Identifiable {
    case compact
    case comfortable

    static let storageKey = "taskBoardPreviewCardDensity"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return "Compact"
        case .comfortable: return "Comfortable"
        }
    }
}

enum V2CardLabelStyle: String, CaseIterable, Identifiable {
    case outline
    case grey
    case dot
    case tinted

    static let storageKey = "taskBoardPreviewLabelStyle"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .outline: return "Outline"
        case .grey: return "Grey"
        case .dot: return "Dot"
        case .tinted: return "Tinted"
        }
    }
}

enum V2Theme {
    private static func dynamicNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    private static func adaptive(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: dynamicNSColor(
            light: NSColor(hex: light, alpha: lightAlpha),
            dark: NSColor(hex: dark, alpha: darkAlpha)
        ))
    }

    // Core TaskBoard Brain adaptive palette with Midnight's seamless white/dark chrome + grey column lanes
    static let windowBackground = adaptive(light: 0xFFFFFF, dark: 0x0B0B0C)
    static let sidebarBackground = adaptive(light: 0xFFFFFF, dark: 0x0B0B0C)
    static let columnBackground = adaptive(light: 0xF4F4F5, dark: 0x111113)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x18181B)
    static let surfaceRaised = adaptive(light: 0xF0F0F2, dark: 0x222226)
    static let surfaceSubtle = adaptive(light: 0xFAFAFA, dark: 0x141416)

    // Hairline borders
    static let border = adaptive(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let borderStrong = adaptive(light: 0x000000, lightAlpha: 0.14, dark: 0xFFFFFF, darkAlpha: 0.14)
    static let borderSubtle = adaptive(light: 0x000000, lightAlpha: 0.055, dark: 0xFFFFFF, darkAlpha: 0.055)

    // Text hierarchy
    static let textPrimary = adaptive(light: 0x18181B, dark: 0xEDEDED)
    static let textSecondary = adaptive(light: 0x52525B, dark: 0xA1A1AA)
    static let textTertiary = adaptive(light: 0xA1A1AA, dark: 0x71717A)

    // Primary buttons & active pills (TaskBoard Brain monochrome: black fill in Light, white fill in Dark)
    static let primaryFill = adaptive(light: 0x0B0B0C, dark: 0xFFFFFF)
    static let primaryFillHover = adaptive(light: 0x0B0B0C, lightAlpha: 0.84, dark: 0xFFFFFF, darkAlpha: 0.88)
    static let primaryForeground = adaptive(light: 0xFFFFFF, dark: 0x0B0B0C)

    // Accents & semantic hues (exact TaskBoard Brain palette)
    static let focusBlue = adaptive(light: 0x2F6FEB, dark: 0x4C8DFF)
    static let focusTintFill = adaptive(light: 0x2F6FEB, lightAlpha: 0.12, dark: 0x4C8DFF, darkAlpha: 0.20)
    static let revisionOrange = adaptive(light: 0xD9580A, dark: 0xFB923C)
    static let dangerRed = adaptive(light: 0xDC2626, dark: 0xEF4444)
    static let overdueRed = adaptive(light: 0xDC2626, dark: 0xF87171)
    static let doneGreen = adaptive(light: 0x16A34A, dark: 0x22C55E)

    // Chips, tracks & badges (pure white/surface in Light mode; no grey pill backgrounds)
    static let chipFill = adaptive(light: 0xFFFFFF, dark: 0x18181B)
    static let chipSurface = adaptive(light: 0xFFFFFF, dark: 0x18181B)
    static let chipSubtleFill = adaptive(light: 0xFFFFFF, dark: 0x18181B)
    static let chipSubtleText = adaptive(light: 0x52525B, dark: 0x71717A)
    static let pillTrackBackground = adaptive(light: 0xFFFFFF, dark: 0x18181B)
    static let sidebarBadgeSelectedFill = adaptive(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.08)

    // Whisper-quiet Midnight shadows & translucent neutral-gray modal backdrop
    static let cardShadow = adaptive(light: 0x000000, lightAlpha: 0.035, dark: 0x000000, darkAlpha: 0.0)
    static let cardHoverShadow = adaptive(light: 0x000000, lightAlpha: 0.075, dark: 0x000000, darkAlpha: 0.28)
    static let listRowHoverShadow = adaptive(light: 0x000000, lightAlpha: 0.05, dark: 0x000000, darkAlpha: 0.20)
    static let iconButtonHoverShadow = adaptive(light: 0x000000, lightAlpha: 0.08, dark: 0x000000, darkAlpha: 0.28)
    static let modalBackdrop = adaptive(light: 0x18181B, lightAlpha: 0.26, dark: 0x0B0B0C, darkAlpha: 0.64)
    static let modalShadow = adaptive(light: 0x000000, lightAlpha: 0.14, dark: 0x000000, darkAlpha: 0.55)
    static let toastShadow = adaptive(light: 0x000000, lightAlpha: 0.10, dark: 0x000000, darkAlpha: 0.45)

    // Midnight-inspired crisp geometry & shared chrome height
    static let topBarHeight: CGFloat = 64
    static let cardRadius: CGFloat = 9
    static let columnRadius: CGFloat = 12
    static let buttonRadius: CGFloat = 7
    static let composerRadius: CGFloat = 12
    static let modalRadius: CGFloat = 10

    static let cardShape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
    static let buttonShape = RoundedRectangle(cornerRadius: buttonRadius, style: .continuous)

    // Typography (SF Pro)
    static let titleLarge = Font.system(size: 18, weight: .semibold)
    static let titleMedium = Font.system(size: 13.5, weight: .semibold)
    static let cardTitle = Font.system(size: 13.5, weight: .medium)
    static let bodyRegular = Font.system(size: 13.5, weight: .regular)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let meta = Font.system(size: 11.5, weight: .medium)
    static let micro = Font.system(size: 11, weight: .medium)
    static let sectionHeader = Font.system(size: 10.5, weight: .semibold)

    // Animations
    static let snappy = Animation.snappy(duration: 0.22)
    static let spring = Animation.spring(response: 0.30, dampingFraction: 0.84)

    // Dynamic AppKit colors
    static let windowNSColor = dynamicNSColor(
        light: NSColor(hex: 0xFFFFFF),
        dark: NSColor(hex: 0x0B0B0C)
    )
    static let textPrimaryNSColor = dynamicNSColor(
        light: NSColor(hex: 0x18181B),
        dark: NSColor(hex: 0xEDEDED)
    )
    static let insertionPointNSColor = dynamicNSColor(
        light: NSColor(hex: 0x18181B),
        dark: NSColor(hex: 0xFFFFFF)
    )

    static func statusColor(_ status: TodoStatus) -> Color {
        switch status {
        case .needsMe: return adaptive(light: 0xD97706, dark: 0xF5A524)
        case .inProgress: return adaptive(light: 0x2F6FEB, dark: 0x4C8DFF)
        case .agentReview: return adaptive(light: 0x059669, dark: 0x34D399)
        case .waiting: return adaptive(light: 0x7C3AED, dark: 0xA78BFA)
        case .scheduled: return adaptive(light: 0x0D9488, dark: 0x2DD4BF)
        case .backlog: return adaptive(light: 0x64748B, dark: 0x94A3B8)
        case .done: return doneGreen
        case .archived: return adaptive(light: 0x71717A, dark: 0x71717A)
        }
    }

    static func statusShortLabel(_ status: TodoStatus) -> String {
        switch status {
        case .inProgress: return "Agents working"
        case .agentReview: return "Agent review"
        case .waiting: return "Follow-ups"
        default: return status.label
        }
    }

    static func priorityColor(_ priority: TodoPriority) -> Color {
        switch priority {
        case .high: return adaptive(light: 0xDC2626, dark: 0xF87171)
        case .medium: return adaptive(light: 0xC26A0A, dark: 0xF5A524)
        case .low: return adaptive(light: 0x71717A, dark: 0x71717A)
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Custom Flow Layout for Wrapping Chips

struct V2FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            totalWidth = max(totalWidth, min(x - spacing, maxWidth))
        }
        return CGSize(width: totalWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

// MARK: - Custom Grok-Style Controls

struct V2PillSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(V2Theme.snappy) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? V2Theme.primaryFill : V2Theme.surfaceRaised)
                    .overlay(Capsule().strokeBorder(isOn ? Color.clear : V2Theme.borderStrong, lineWidth: 1))
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(isOn ? V2Theme.primaryForeground : V2Theme.textSecondary)
                    .frame(width: 14, height: 14)
                    .padding(3)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct V2ThemeSegmentedPill: View {
    @Binding var themeRaw: String
    @State private var hoveredMode: V2ThemeMode?

    private var current: V2ThemeMode {
        V2ThemeMode(rawValue: themeRaw) ?? .light
    }

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius + 1, style: .continuous)
        let itemShape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius - 1, style: .continuous)

        HStack(spacing: 2) {
            ForEach(V2ThemeMode.allCases) { mode in
                let active = current == mode
                let hovered = hoveredMode == mode
                Button {
                    withAnimation(V2Theme.snappy) {
                        themeRaw = mode.rawValue
                    }
                } label: {
                    Image(systemName: mode.iconName)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .foregroundStyle(
                            active ? V2Theme.textPrimary : (hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                        )
                        .frame(width: 26, height: 24)
                        .background(
                            active ? V2Theme.surface : Color.clear,
                            in: itemShape
                        )
                        .shadow(
                            color: active ? V2Theme.cardShadow : .clear,
                            radius: 2,
                            y: 1
                        )
                        .contentShape(itemShape)
                }
                .buttonStyle(.plain)
                .help("Theme: \(mode.label)")
                .accessibilityLabel("\(mode.label) theme")
                .accessibilityAddTraits(active ? .isSelected : [])
                .onHover { inside in
                    withAnimation(V2Theme.snappy) {
                        hoveredMode = inside ? mode : (hoveredMode == mode ? nil : hoveredMode)
                    }
                }
            }
        }
        .padding(3)
        .background(V2Theme.surfaceRaised, in: trackShape)
    }
}

/// Midnight-inspired minimalist chip with TaskBoard Brain semantic colors.
/// Defaults to the clean Outline look (transparent fill, thin tinted stroke, 5.5pt colored dot),
/// and also supports Grey, Dot, and Tinted looks from the top-bar Layout menu.
struct V2StyledChip: View {
    let text: String
    let tint: Color
    var style: V2CardLabelStyle = .outline
    var pulsingDot: Bool = false
    var muted: Bool = false

    var body: some View {
        let effectiveStyle: V2CardLabelStyle = muted ? .outline : style
        let fg: Color = {
            if muted { return V2Theme.textSecondary }
            switch effectiveStyle {
            case .outline: return tint
            case .grey: return V2Theme.textSecondary
            case .dot: return V2Theme.textSecondary
            case .tinted: return tint
            }
        }()
        let bg: Color = {
            if muted { return .clear }
            switch effectiveStyle {
            case .outline: return .clear
            case .grey: return .clear
            case .dot: return .clear
            case .tinted: return tint.opacity(0.13)
            }
        }()
        let stroke: Color = {
            if muted { return V2Theme.border }
            switch effectiveStyle {
            case .outline: return tint.opacity(0.36)
            case .grey: return V2Theme.border
            case .dot: return .clear
            case .tinted: return tint.opacity(0.45)
            }
        }()
        let showDot = !muted
        let hPad: CGFloat = (effectiveStyle == .dot) ? 2 : 7.5

        HStack(spacing: 4.5) {
            if showDot {
                if pulsingDot {
                    V2PulsingDot(color: tint, size: 5.5)
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(fg)
        .frame(height: 21)
        .padding(.horizontal, hPad)
        .background(bg, in: Capsule())
        .overlay(
            Capsule().strokeBorder(stroke, lineWidth: stroke == .clear ? 0 : 1)
        )
    }
}

/// Calm Midnight-style borderless hover-fill icon button for top bars & pane headers.
struct V2TopBarIconButton: View {
    let systemImage: String
    var size: CGFloat = 30
    var iconSize: CGFloat = 13
    var active: Bool = false
    var disabled: Bool = false
    var helpText: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)

        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(
                    disabled
                        ? V2Theme.textTertiary.opacity(0.45)
                        : ((hovered || active) ? V2Theme.textPrimary : V2Theme.textSecondary)
                )
                .frame(width: size, height: size)
                .background(
                    ((hovered || active) && !disabled) ? V2Theme.surfaceRaised : Color.clear,
                    in: shape
                )
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(helpText ?? "")
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2Chip: View {
    let text: String
    var color: Color = V2Theme.textSecondary
    var background: Color = .clear
    var border: Color = V2Theme.border
    var icon: SourceIcon? = nil
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let icon {
                V2SourceIconView(icon, size: 12)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(V2Theme.micro)
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(background, in: Capsule())
        .overlay(Capsule().strokeBorder(border, lineWidth: 1))
        .fixedSize()
    }
}

struct V2PriorityPill: View {
    let priority: TodoPriority?

    var body: some View {
        if let priority {
            let tint = V2Theme.priorityColor(priority)
            V2StyledChip(
                text: priority.rawValue.capitalized,
                tint: priority == .low ? V2Theme.textSecondary : tint,
                style: .outline,
                muted: priority == .low
            )
            .accessibilityLabel("\(priority.rawValue.capitalized) priority")
        }
    }
}

/// Midnight-style horizontal underline tab strip with animated monochrome active bar and optional counts.
struct V2UnderlineTabBar<Tab: Hashable & Identifiable>: View {
    struct Item: Identifiable {
        let tab: Tab
        let title: String
        var count: Int? = nil

        var id: Tab.ID { tab.id }
    }

    let items: [Item]
    @Binding var selection: Tab
    var showBottomDivider: Bool = true

    @Namespace private var underlineNS
    @State private var hoveredTab: Tab?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                ForEach(items) { item in
                    let active = selection == item.tab
                    let hovered = hoveredTab == item.tab

                    Button {
                        withAnimation(V2Theme.snappy) {
                            selection = item.tab
                        }
                    } label: {
                        VStack(spacing: 0) {
                            HStack(spacing: 5) {
                                Text(item.title)
                                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active || hovered ? V2Theme.textPrimary : V2Theme.textSecondary)
                                if let count = item.count, count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(active ? V2Theme.textPrimary : V2Theme.textTertiary)
                                }
                            }
                            .padding(.vertical, 9)

                            ZStack {
                                Rectangle()
                                    .fill(Color.clear)
                                    .frame(height: 2)
                                if active {
                                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                                        .fill(V2Theme.textPrimary)
                                        .frame(height: 2)
                                        .matchedGeometryEffect(id: "v2UnderlineTabActive", in: underlineNS)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        hoveredTab = inside ? item.tab : (hoveredTab == item.tab ? nil : hoveredTab)
                    }
                }
                Spacer(minLength: 0)
            }
            if showBottomDivider {
                Rectangle()
                    .fill(V2Theme.border)
                    .frame(height: 1)
            }
        }
    }
}

enum V2TaskPaneTab: String, CaseIterable, Identifiable {
    case action
    case work
    case conversation
    case details

    var id: String { rawValue }

    var label: String {
        switch self {
        case .action: return "Action"
        case .work: return "Work"
        case .conversation: return "Chat"
        case .details: return "Details"
        }
    }
}

enum V2AgentPaneTab: String, CaseIterable, Identifiable {
    case overview
    case memory

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: return "Overview"
        case .memory: return "Memory & tools"
        }
    }
}

struct V2StatusDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

struct V2PulsingDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        // Static crisp halo dot (avoids 60fps continuous CoreAnimation compositing across cards)
        ZStack {
            Circle()
                .fill(color.opacity(0.22))
                .frame(width: size * 1.9, height: size * 1.9)
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size + 4, height: size + 4)
    }
}

struct V2PrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(disabled ? V2Theme.textTertiary : V2Theme.primaryForeground)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                (disabled ? V2Theme.surfaceRaised : (hovered ? V2Theme.primaryFillHover : V2Theme.primaryFill)),
                in: RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2SecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
            }
            .foregroundStyle(disabled ? V2Theme.textTertiary : V2Theme.textPrimary)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5.5 : 8)
            .background(
                (hovered && !disabled ? V2Theme.surfaceRaised : V2Theme.surface),
                in: RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous)
                    .strokeBorder(hovered && !disabled ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: V2Theme.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2DestructiveGhostButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
            }
            .foregroundStyle(disabled ? V2Theme.textTertiary : V2Theme.dangerRed)
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 6 : 8)
            .background(
                hovered && !disabled ? V2Theme.dangerRed.opacity(0.11) : Color.clear,
                in: RoundedRectangle(cornerRadius: compact ? 8 : V2Theme.buttonRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 8 : V2Theme.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2GhostButton: View {
    let title: String
    var systemImage: String? = nil
    var compact: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                Text(title)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
            }
            .foregroundStyle(disabled ? V2Theme.textTertiary : (hovered ? V2Theme.textPrimary : V2Theme.textSecondary))
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 5 : 7)
            .background(
                hovered && !disabled ? V2Theme.surfaceRaised : Color.clear,
                in: RoundedRectangle(cornerRadius: compact ? 8 : V2Theme.buttonRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : V2Theme.buttonRadius, style: .continuous)
                    .strokeBorder(hovered && !disabled ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 8 : V2Theme.buttonRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}

struct V2IconCircleButton: View {
    let systemImage: String
    var size: CGFloat = 32
    var iconSize: CGFloat = 13
    var disabled: Bool = false
    var helpText: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(disabled ? V2Theme.textTertiary.opacity(0.45) : (hovered ? V2Theme.textPrimary : V2Theme.textSecondary))
                .frame(width: size, height: size)
                .background(
                    (hovered && !disabled ? V2Theme.surfaceRaised : V2Theme.surface),
                    in: Circle()
                )
                .overlay(Circle().strokeBorder(hovered && !disabled ? V2Theme.borderStrong : V2Theme.border, lineWidth: 1))
                .shadow(
                    color: disabled ? .clear : (hovered ? V2Theme.iconButtonHoverShadow : V2Theme.cardShadow),
                    radius: hovered ? 10 : 4,
                    y: hovered ? 4 : 1.5
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(helpText ?? "")
        .onHover { inside in
            withAnimation(V2Theme.snappy) { hovered = inside }
        }
    }
}
#endif
