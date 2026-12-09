#if os(macOS)
import AppKit
import SwiftUI

package enum DesignSystem {
    package static let unit: CGFloat = 8
    package static let compact = unit / 2
    package static let inset = unit * 2
    package static let rowRadius: CGFloat = 10
    package static let dotSize: CGFloat = 6
    package static let ringStroke: CGFloat = 5
    package static let ringTrack = PanelPalette(dark: .white.opacity(0.22), light: .black.opacity(0.15))
    package static let spring = Animation.spring(response: 0.32, dampingFraction: 0.85)

    package static var rowShape: RoundedRectangle { .rect(cornerRadius: rowRadius) }

    package static func ringColor(for percent: Double) -> Color {
        if percent < 60 { return .green }
        if percent <= 85 { return .yellow }
        return .red
    }

    package static func statusColor(_ status: TodoStatus) -> Color {
        switch status {
        case .needsMe, .inProgress: return PanelStyle.accent
        case .agentReview: return .mint
        case .waiting: return .orange
        case .scheduled: return .yellow
        case .backlog: return .secondary
        case .done: return .green
        case .archived: return .gray
        }
    }

    package static func priorityColor(_ priority: TodoPriority) -> Color {
        switch priority {
        case .high: return .red
        case .medium: return .orange
        case .low: return .green
        }
    }
}

package extension EnvironmentValues {
    // ImageRenderer omits the entire native glass subtree.
    @Entry var rendersPanelGlass = true
    @Entry var isInsidePanelGlass = false
    @Entry var panelGlassSettings = PanelGlassSettings()
}

package enum PanelAppearance: String, CaseIterable {
    case dark, light, system

    private static let key = "appearance"
    private static let migrationKey = "appearanceDefaultsV9"

    package static func load(defaults: UserDefaults? = PanelGlassSettings.panelDefaults) -> Self {
        if let defaults, !defaults.bool(forKey: migrationKey) {
            if defaults.string(forKey: key) == Self.system.rawValue {
                defaults.set(Self.dark.rawValue, forKey: key)
            }
            defaults.set(true, forKey: migrationKey)
        }
        return Self(rawValue: defaults?.string(forKey: key) ?? "") ?? .dark
    }

    package func save(defaults: UserDefaults? = PanelGlassSettings.panelDefaults) {
        _ = Self.load(defaults: defaults)
        defaults?.set(rawValue, forKey: Self.key)
    }

    package var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor package var appKitAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

package struct PanelPalette: ShapeStyle {
    let dark: Color
    let light: Color
    var highContrastLight: Color? = nil

    package func resolve(in environment: EnvironmentValues) -> Color {
        if environment.colorScheme == .dark { return dark }
        if environment.colorSchemeContrast == .increased, let highContrastLight { return highContrastLight }
        return light
    }
}

package struct PanelGlassSettings: Equatable {
    package enum Style: String, CaseIterable {
        case glass, solid

        package func save(defaults: UserDefaults? = PanelGlassSettings.panelDefaults) {
            defaults?.set(rawValue, forKey: PanelGlassSettings.styleKey)
        }
    }

    private static let styleKey = "panelStyle"
    package static let defaultsDomain = "dev.taskboard.app"
    package static var panelDefaults: UserDefaults? {
        if Bundle.main.bundleIdentifier == defaultsDomain { return .standard }
        return UserDefaults(suiteName: defaultsDomain)
    }

    package let style: Style
    package enum Variant: String { case clear, regular, tinted }

    let sidePanel: Bool
    package let variant: Variant
    package let materialAppearance: PanelAppearance
    package let white: Double
    package let dim: Double
    package let tintGray: Double
    package let tintOpacity: Double
    package let backdropMaterial: NSVisualEffectView.Material = .hudWindow

    package init(defaults: UserDefaults? = Self.panelDefaults, sidePanel: Bool = false) {
        let style = Style(rawValue: defaults?.string(forKey: Self.styleKey) ?? "") ?? .glass
        self.init(style: style, defaults: defaults, sidePanel: sidePanel)
    }

    package init(style: Style, defaults: UserDefaults? = Self.panelDefaults, sidePanel: Bool = false) {
        self.style = style
        self.sidePanel = sidePanel
        dim = Self.opacity("glassDim", defaults: defaults) ?? 0.05
        if sidePanel {
            variant = Variant(rawValue: defaults?.string(forKey: "glassVariant") ?? "") ?? .tinted
            let appearance = defaults?.string(forKey: "glassMaterialAppearance")
            materialAppearance = appearance == "auto" ? .system : PanelAppearance(rawValue: appearance ?? "") ?? .light
            white = Self.opacity("glassWhite", defaults: defaults) ?? 0
            tintGray = Self.opacity("glassTintGray", defaults: defaults) ?? 0.32
            tintOpacity = Self.opacity("glassTintOpacity", defaults: defaults) ?? 0.65
        } else {
            variant = .regular
            materialAppearance = .dark
            white = 0
            tintGray = 0
            tintOpacity = 0
        }
    }

    private static func opacity(_ key: String, defaults: UserDefaults?) -> Double? {
        guard let value = defaults?.object(forKey: key) as? NSNumber,
              (0...1).contains(value.doubleValue) else { return nil }
        return value.doubleValue
    }

    package func resolvedAppearance(_ appearance: PanelAppearance) -> PanelAppearance {
        style == .glass ? .dark : appearance
    }
}

package struct PanelThemePickers: View {
    @Binding var style: PanelGlassSettings.Style
    @Binding var appearance: PanelAppearance

    package init(style: Binding<PanelGlassSettings.Style>, appearance: Binding<PanelAppearance>) {
        _style = style
        _appearance = appearance
    }

    package var body: some View {
        Picker("Style", selection: $style) {
            ForEach(PanelGlassSettings.Style.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
        if style == .solid {
            Picker("Appearance", selection: $appearance) {
                ForEach(PanelAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        }
    }
}

package struct BackdropBlurView: NSViewRepresentable {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let material: NSVisualEffectView.Material
    let cornerRadius: CGFloat

    @Environment(\.panelGlassSettings) private var settings

    package init(material: NSVisualEffectView.Material = .hudWindow, cornerRadius: CGFloat = 0) {
        self.material = material
        self.cornerRadius = cornerRadius
    }

    package func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.wantsLayer = true
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    package func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.appearance = NSAppearance(named: .darkAqua)
        view.isHidden = reduceTransparency || settings.style == .solid
        view.layer?.cornerRadius = cornerRadius
    }
}

package enum PanelStyle {
    package static let cardRadius: CGFloat = 24
    package static let gaugeRadius: CGFloat = 22
    package static let itemShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    package static let lightFill = PanelPalette(dark: .white.opacity(0.08), light: .black.opacity(0.06))
    package static let accent = Color.blue
    static let primaryActionFill = accent.mix(with: .black, by: 0.22)
    package static let solidFill = PanelPalette(
        dark: Color(red: 28.0 / 255, green: 28.0 / 255, blue: 30.0 / 255),
        light: Color(red: 242.0 / 255, green: 242.0 / 255, blue: 247.0 / 255)
    )
    package static let spacing: CGFloat = 10
    package static let inset: CGFloat = 12
    package static let rowSpacing: CGFloat = 4
    package static let tileInset: CGFloat = 14
    package static let listVerticalInset: CGFloat = 13.5
    package static let primaryText = PanelPalette(dark: .white, light: .black.opacity(0.88), highContrastLight: .black)
    package static let secondaryText = PanelPalette(dark: .white.opacity(0.62), light: .black.opacity(0.55),
                                                    highContrastLight: .black.opacity(0.78))
    package static let title = Font.system(size: 13, weight: .semibold)
    package static let row = title
    package static let secondary = Font.system(size: 11, weight: .medium)
    package static let gaugePercent = Font.system(size: 12, weight: .semibold).monospacedDigit()
    package static let gaugeDetail = Font.system(size: 10, weight: .medium).monospacedDigit()
    package static let button = Font.system(size: 12, weight: .medium)
    package static let textShadow = Color.black.opacity(0.35)
    package static let textShadowRadius: CGFloat = 1.5
    package static let textShadowOffset: CGFloat = 0.5
    package static let rimWidth: CGFloat = 1
    package static let rim = LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.10)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
    static let sidePanelRim = LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.28)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
    static let snapshotGlassFill = Color(white: 0.42).opacity(0.74)
    static let nestedGlassFill = Color.white.opacity(0.10)
    package static let buttonHorizontalInset: CGFloat = 10
    package static let buttonVerticalInset: CGFloat = 2
}

package struct ControlCenterCard: ViewModifier {
    private let cornerRadius: CGFloat

    package init(cornerRadius: CGFloat = PanelStyle.cardRadius) {
        self.cornerRadius = cornerRadius
    }

    package func body(content: Content) -> some View {
        content.modifier(PanelGlass<RoundedRectangle>(
            shape: .rect(cornerRadius: cornerRadius, style: .continuous),
            cornerRadius: cornerRadius
        ))
    }
}

@available(macOS 26.0, *)
private struct SidePanelGlassMaterial: NSViewRepresentable {
    let settings: PanelGlassSettings
    let radius: CGFloat

    func makeNSView(context: Context) -> NSGlassEffectView {
        NSGlassEffectView()
    }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        view.style = settings.variant == .clear ? .clear : .regular
        view.tintColor = settings.variant == .tinted
            ? NSColor(srgbRed: settings.tintGray, green: settings.tintGray, blue: settings.tintGray,
                      alpha: settings.tintOpacity)
            : nil
        view.appearance = settings.materialAppearance.appKitAppearance
        view.cornerRadius = radius
    }
}

struct PanelGlass<Surface: InsettableShape>: ViewModifier {
    @Environment(\.rendersPanelGlass) private var rendersGlass
    @Environment(\.panelGlassSettings) private var settings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isInsidePanelGlass) private var isNested
    let shape: Surface
    var cornerRadius: CGFloat? = nil
    var primary = false

    private var rim: LinearGradient {
        settings.sidePanel && settings.style == .glass && !isNested ? PanelStyle.sidePanelRim : PanelStyle.rim
    }

    func body(content: Content) -> some View {
        content
            .environment(\.isInsidePanelGlass, true)
            .background {
                surface.allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(rim, lineWidth: PanelStyle.rimWidth)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder private var surface: some View {
        if reduceTransparency || settings.style == .solid {
            shape.fill(primary ? AnyShapeStyle(PanelStyle.primaryActionFill) : AnyShapeStyle(PanelStyle.solidFill))
        } else if isNested {
            shape.fill(PanelStyle.nestedGlassFill)
        } else if !rendersGlass {
            shape.fill(PanelStyle.snapshotGlassFill)
                .overlay { shape.fill(.black.opacity(settings.dim)) }
                .overlay { shape.fill(.white.opacity(settings.white)) }
        } else if settings.sidePanel {
            GeometryReader { geometry in
                let radius = min(geometry.size.width, geometry.size.height) / 2
                let effectiveRadius = min(cornerRadius ?? radius, radius)
                if #available(macOS 26.0, *) {
                    SidePanelGlassMaterial(settings: settings, radius: effectiveRadius)
                        .clipShape(shape)
                        .overlay { shape.fill(.black.opacity(settings.dim)) }
                        .overlay { shape.fill(.white.opacity(settings.white)) }
                } else {
                    BackdropBlurView(material: settings.backdropMaterial, cornerRadius: effectiveRadius)
                        .clipShape(shape)
                        .overlay { shape.fill(.black.opacity(settings.dim)) }
                        .overlay { shape.fill(.white.opacity(settings.white)) }
                }
            }
        } else if #available(macOS 26, *) {
            Color.clear
                .glassEffect(.regular.tint(.black.opacity(settings.dim)), in: shape)
                .clipShape(shape)
        } else {
            GeometryReader { geometry in
                let radius = min(geometry.size.width, geometry.size.height) / 2
                BackdropBlurView(material: settings.backdropMaterial,
                                 cornerRadius: min(cornerRadius ?? radius, radius))
                    .overlay { shape.fill(.black.opacity(settings.dim)) }
                    .clipShape(shape)
            }
        }
    }
}

package struct PanelRow: ViewModifier {
    private let highlighted: Bool

    package init(highlighted: Bool = false) { self.highlighted = highlighted }

    package func body(content: Content) -> some View {
        content
            .padding(DesignSystem.compact)
            .background(highlighted ? AnyShapeStyle(PanelStyle.lightFill) : AnyShapeStyle(.clear), in: DesignSystem.rowShape)
            .contentShape(DesignSystem.rowShape)
    }
}

package struct PanelSegmentedPicker<Value: RawRepresentable & CaseIterable & Hashable>: View
where Value.RawValue == String, Value.AllCases: RandomAccessCollection {
    @Binding var selection: Value
    let label: String

    package init(_ label: String, selection: Binding<Value>) {
        self.label = label
        _selection = selection
    }

    package var body: some View {
        HStack(spacing: DesignSystem.compact) {
            ForEach(Value.allCases, id: \.self) { value in
                Button {
                    selection = value
                } label: {
                    Text(value.rawValue)
                        .font(PanelStyle.title)
                        .foregroundStyle(selection == value ? AnyShapeStyle(Color.white) : AnyShapeStyle(PanelStyle.primaryText))
                        .frame(minWidth: 96, minHeight: 32)
                        .background {
                            if selection == value {
                                Capsule().fill(PanelStyle.lightFill)
                            }
                        }
                        .modifier(PanelGlass(shape: Capsule(), primary: selection == value))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

package struct PanelSectionHeader: View {
    private let title: String

    package init(title: String) { self.title = title }

    package var body: some View {
        Text(title)
            .font(PanelStyle.title)
            .foregroundStyle(PanelStyle.primaryText)
            .panelTextShadow()
            .accessibilityAddTraits(.isHeader)
    }
}

private struct PanelTextShadow: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.shadow(color: colorScheme == .dark ? PanelStyle.textShadow : .clear,
                       radius: PanelStyle.textShadowRadius, y: PanelStyle.textShadowOffset)
    }
}

package extension View {
    func panelTextShadow() -> some View { modifier(PanelTextShadow()) }
}

package extension View {
    func glassCapsule(primary: Bool = false) -> some View {
        font(PanelStyle.button)
            .foregroundStyle(primary ? AnyShapeStyle(Color.white) : AnyShapeStyle(PanelStyle.primaryText))
            .panelTextShadow()
            .padding(.horizontal, PanelStyle.buttonHorizontalInset)
            .padding(.vertical, PanelStyle.buttonVerticalInset)
            .modifier(PanelGlass(shape: Capsule(), primary: primary))
            .contentShape(Capsule())
    }

    func glassCircle() -> some View {
        font(PanelStyle.row)
            .foregroundStyle(PanelStyle.primaryText)
            .panelTextShadow()
            .frame(width: 28, height: 28)
            .modifier(PanelGlass(shape: Circle()))
            .contentShape(Circle())
    }
}
#endif
