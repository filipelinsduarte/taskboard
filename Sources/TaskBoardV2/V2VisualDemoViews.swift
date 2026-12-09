import SwiftUI

// MARK: - Live Interactive Visual Component & Message Tone Demos for Taste Lab

struct V2TastePreviewSurface: View {
    let preview: V2ABPreviewKind
    let replayNonce: Int

    var body: some View {
        switch preview {
        case .visual(let demoID):
            V2VisualComponentDemo(demoID: demoID, replayNonce: replayNonce)
        case .message(let msg):
            V2MessageToneCardDemo(message: msg)
        }
    }
}

struct V2VisualComponentDemo: View {
    let demoID: V2VisualDemoID
    let replayNonce: Int

    @State private var animatedIn = true
    @State private var hovered = false
    @State private var activeTab = 0
    @State private var loadingStage = 1

    var body: some View {
        Group {
            switch demoID {
            case .cardSwissFlat:
                cardSwissFlatDemo
            case .cardSoftElevated:
                cardSoftElevatedDemo
            case .calloutFourSided:
                calloutFourSidedDemo
            case .calloutLeftStripe:
                calloutLeftStripeDemo
            case .motionCrispEaseOut:
                motionDemo(isSpring: false)
            case .motionBouncySpring:
                motionDemo(isSpring: true)
            case .loadingNarratedInstant:
                tabsAndLoadingDemo(instantNarrated: true)
            case .loadingSpinnerSlide:
                tabsAndLoadingDemo(instantNarrated: false)
            case .tableOperatorDense:
                tableDemo(dense: true)
            case .tableSpaciousCards:
                tableDemo(dense: false)
            case .paletteSwissWhite:
                paletteDemo(swiss: true)
            case .paletteWarmEditorial:
                paletteDemo(swiss: false)
            case .navNeutralPill:
                navSelectionDemo(neutral: true)
            case .navSaturatedFill:
                navSelectionDemo(neutral: false)
            case .kpiCompactTabular:
                kpiDemo(compact: true)
            case .kpiHeroGradient:
                kpiDemo(compact: false)
            case .cardHybridChatGPTFavicon:
                cardHybridDemo(elevated: true)
            case .cardHybridRoundedSwiss:
                cardHybridDemo(elevated: false)
            case .tableSemiCompactClean:
                tableSemiCompactDemo(withPills: false)
            case .tableSemiCompactPill:
                tableSemiCompactDemo(withPills: true)
            case .loaderSpinnerNarrated:
                loaderHybridDemo(withBar: false)
            case .loaderProgressNarrated:
                loaderHybridDemo(withBar: true)
            case .webHeroSplitProduct:
                webHeroSplitDemo
            case .webHeroCenteredInput:
                webHeroCenteredDemo
            case .webPricingSliderCards:
                webPricingSliderDemo
            case .webPricingChecklistMatrix:
                webPricingMatrixDemo
            case .webComparisonVerdictGrid:
                webComparisonGridDemo
            case .webComparisonEditorialBands:
                webComparisonEditorialDemo
            case .webProofMetricLogos:
                webProofMetricLogosDemo
            case .webProofFounderQuote:
                webProofFounderQuoteDemo
            }
        }
        .frame(maxWidth: .infinity, minHeight: 168, alignment: .center)
        .padding(14)
        .background(Color(red: 0.97, green: 0.97, blue: 0.98), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.black.opacity(0.06), lineWidth: 1)
        )
        .onChange(of: replayNonce) { _, _ in
            replayAnimation()
        }
    }

    private func replayAnimation() {
        animatedIn = false
        loadingStage = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            animatedIn = true
            loadingStage = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            loadingStage = 2
        }
    }

    // 1A. Swiss / AIM Flat Hairline Card
    private var cardSwissFlatDemo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("AI VISIBILITY · CHATGPT")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.33, green: 0.36, blue: 0.42))
                Spacer()
                Text("+6.4%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
            }
            Text("42.8%")
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .foregroundStyle(Color(red: 0.07, green: 0.07, blue: 0.07))
            Text("Mentioned across 18 of 42 tracked buyer prompts")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(red: 0.33, green: 0.36, blue: 0.42))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1)
        )
    }

    // 1B. Soft Elevated Card
    private var cardSoftElevatedDemo: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("AI Visibility")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                Spacer()
                Text("+6.4%")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.06, green: 0.64, blue: 0.50).opacity(0.12), in: Capsule())
            }
            Text("42.8%")
                .font(.system(size: 26, weight: .bold).monospacedDigit())
                .foregroundStyle(Color(red: 0.11, green: 0.10, blue: 0.09))
            Text("Mentioned across 18 of 42 tracked buyer prompts")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(hovered ? 0.12 : 0.07), radius: hovered ? 14 : 9, y: hovered ? 6 : 3)
        .offset(y: hovered ? -2 : 0)
        .animation(.easeOut(duration: 0.18), value: hovered)
        .onHover { hovered = $0 }
    }

    // 2A. 4-Sided Bordered Callout Card
    private var calloutFourSidedDemo: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color(red: 0.70, green: 0.19, blue: 0.04))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Key Citation Finding")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.09))
                Text("62% of buyer prompts cite third-party Reddit comparisons before brand pages.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(red: 0.35, green: 0.34, blue: 0.32))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.99, green: 0.97, blue: 0.95), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(red: 0.91, green: 0.85, blue: 0.80), lineWidth: 1)
        )
    }

    // 2B. 3px Left Accent Stripe Callout
    private var calloutLeftStripeDemo: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color(red: 0.70, green: 0.32, blue: 0.70))
                .frame(width: 3.5)
            VStack(alignment: .leading, spacing: 4) {
                Text("Key Citation Finding")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.09))
                Text("62% of buyer prompts cite third-party Reddit comparisons before brand pages.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(red: 0.35, green: 0.34, blue: 0.32))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            Spacer(minLength: 0)
        }
        .background(Color(red: 0.96, green: 0.90, blue: 0.96), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // 3A & 3B. Live Motion Curve Comparison (Ease-Out vs Bouncy Spring)
    private func motionDemo(isSpring: Bool) -> some View {
        let rows: [(String, String, Color)] = [
            ("ChatGPT", "48.2%", Color(red: 0.06, green: 0.64, blue: 0.50)),
            ("Gemini", "39.0%", Color(red: 0.26, green: 0.52, blue: 0.96)),
            ("Perplexity", "31.5%", Color(red: 0.55, green: 0.36, blue: 0.96)),
        ]
        return VStack(spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                HStack(spacing: 8) {
                    Circle().fill(row.2).frame(width: 7, height: 7)
                    Text(row.0)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                    Spacer()
                    Text(row.1)
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                )
                .opacity(animatedIn ? 1 : 0)
                .offset(y: animatedIn ? 0 : (isSpring ? 24 : 12))
                .scaleEffect(animatedIn ? 1.0 : (isSpring ? 0.90 : 0.985))
                .animation(
                    isSpring
                        ? .spring(response: 0.48, dampingFraction: 0.52).delay(Double(idx) * 0.08)
                        : .timingCurve(0.22, 1, 0.36, 1, duration: 0.42).delay(Double(idx) * 0.06),
                    value: animatedIn
                )
            }
            HStack {
                Spacer()
                Button("Replay") { replayAnimation() }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.20, green: 0.43, blue: 0.92))
                    .buttonStyle(.plain)
            }
        }
    }

    // 4A & 4B. Instant Calm Tabs + Narrated Loader vs Sliding Tabs + Spinner
    private func tabsAndLoadingDemo(instantNarrated: Bool) -> some View {
        let tabs = ["Overview", "Citations", "Gaps"]
        let stages = ["Scanning 142 prompts...", "Verifying live citations...", "Ready: 18 high-intent threads"]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { idx, label in
                    Button {
                        if instantNarrated {
                            activeTab = idx
                        } else {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                                activeTab = idx
                            }
                        }
                    } label: {
                        Text(label)
                            .font(.system(size: 11, weight: activeTab == idx ? .semibold : .medium))
                            .foregroundStyle(activeTab == idx ? Color.white : Color(red: 0.34, green: 0.37, blue: 0.42))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                activeTab == idx ? Color(red: 0.09, green: 0.09, blue: 0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(3)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))

            if instantNarrated {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(red: 0.09, green: 0.56, blue: 0.32))
                            .frame(width: 6, height: 6)
                        Text(stages[min(loadingStage, stages.count - 1)])
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.15))
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.07))
                            Capsule()
                                .fill(Color(red: 0.12, green: 0.13, blue: 0.15))
                                .frame(width: geo.size.width * (loadingStage == 0 ? 0.32 : (loadingStage == 1 ? 0.68 : 1.0)))
                                .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.35), value: loadingStage)
                        }
                    }
                    .frame(height: 4)
                    Text("Tab \(tabs[activeTab]) switches at 0ms with narrated stage status.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(red: 0.44, green: 0.46, blue: 0.50))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading \(tabs[activeTab])...")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(red: 0.44, green: 0.46, blue: 0.50))
                    Spacer()
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
            }
        }
    }

    // 5A & 5B. Data Table Density
    private func tableDemo(dense: Bool) -> some View {
        let items: [(String, String, String)] = [
            ("Acme Analytics", "46.2%", "#1"),
            ("PulseHub", "31.8%", "#2"),
            ("New Rival", dense ? "-" : "0%", dense ? "-" : "#0"),
        ]
        return VStack(spacing: 0) {
            HStack {
                Text("BRAND")
                Spacer()
                Text("VISIBILITY").frame(width: 66, alignment: .trailing)
                Text("RANK").frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: dense ? 9.5 : 10.5, weight: .bold))
            .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
            .padding(.horizontal, 10)
            .padding(.vertical, dense ? 6 : 8)
            .background(Color(red: 0.96, green: 0.97, blue: 0.98))

            ForEach(Array(items.enumerated()), id: \.offset) { idx, row in
                Divider()
                HStack {
                    Text(row.0)
                        .font(.system(size: dense ? 11.5 : 13, weight: .medium))
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                    Spacer()
                    if dense {
                        Text(row.1)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(row.1 == "-" ? Color.gray : Color(red: 0.11, green: 0.11, blue: 0.12))
                            .frame(width: 66, alignment: .trailing)
                    } else {
                        Text(row.1)
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.70, green: 0.32, blue: 0.70).opacity(0.14), in: Capsule())
                            .foregroundStyle(Color(red: 0.50, green: 0.20, blue: 0.50))
                            .frame(width: 66, alignment: .trailing)
                    }
                    Text(row.2)
                        .font(.system(size: dense ? 11.5 : 12.5).monospacedDigit())
                        .foregroundStyle(Color(red: 0.40, green: 0.43, blue: 0.48))
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, dense ? 6 : 10)
                .background(idx == 0 && dense ? Color(red: 0.97, green: 0.97, blue: 0.98) : Color.white)
            }
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.88, green: 0.89, blue: 0.91), lineWidth: 1))
    }

    // 6A & 6B. Swiss Pure White + Rust vs Warm Paper Editorial
    private func paletteDemo(swiss: Bool) -> some View {
        let bg = swiss ? Color.white : Color(red: 0.973, green: 0.969, blue: 0.961)
        let ink = swiss ? Color(red: 0.067, green: 0.067, blue: 0.067) : Color(red: 0.102, green: 0.098, blue: 0.094)
        let accent = swiss ? Color(red: 0.702, green: 0.188, blue: 0.039) : Color(red: 0.761, green: 0.384, blue: 0.165)
        let border = swiss ? Color(red: 0.847, green: 0.847, blue: 0.847) : Color(red: 0.910, green: 0.906, blue: 0.890)
        let radius: CGFloat = swiss ? 3 : 10

        return VStack(alignment: .leading, spacing: 8) {
            Text(swiss ? "Q4 CITATION AUDIT" : "Q4 CITATION AUDIT")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
            Text("Where AI models pull your brand answers")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ink)
            HStack(spacing: 8) {
                Text("142 prompts")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(accent, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                Text("8 verified domains")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ink.opacity(0.70))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(border, lineWidth: 1))
    }

    // 7A & 7B. Active Nav Selection
    private func navSelectionDemo(neutral: Bool) -> some View {
        let items = [("Overview", true), ("Prompts", false), ("Citations", false)]
        return VStack(spacing: 4) {
            ForEach(items, id: \.0) { label, selected in
                HStack(spacing: 8) {
                    if neutral {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(selected ? Color(red: 0.70, green: 0.32, blue: 0.70) : Color.clear)
                            .frame(width: 3, height: 15)
                    }
                    Text(label)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(
                            selected
                                ? (neutral ? Color(red: 0.10, green: 0.10, blue: 0.11) : Color.white)
                                : Color(red: 0.36, green: 0.39, blue: 0.44)
                        )
                    Spacer()
                    if selected {
                        Text("42")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(neutral ? Color(red: 0.36, green: 0.39, blue: 0.44) : Color.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    selected
                        ? (neutral ? Color(red: 0.94, green: 0.95, blue: 0.96) : Color(red: 0.70, green: 0.32, blue: 0.70))
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
        }
        .padding(8)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
    }

    // 8A & 8B. KPI Stat Grammar
    private func kpiDemo(compact: Bool) -> some View {
        if compact {
            return AnyView(
                HStack(spacing: 8) {
                    ForEach([("REDDIT MRR", "$20.2K", "9 accounts"), ("STICK RATE", "94.1%", "last 30d")], id: \.0) { k in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(k.0)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                            Text(k.1)
                                .font(.system(size: 20, weight: .bold).monospacedDigit())
                                .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                            Text(k.2)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(red: 0.45, green: 0.48, blue: 0.53))
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.88, green: 0.89, blue: 0.91), lineWidth: 1))
                    }
                }
            )
        } else {
            return AnyView(
                VStack(alignment: .leading, spacing: 10) {
                    Text("Monthly Recurring Revenue")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.42, green: 0.22, blue: 0.52))
                    Text("$20,200")
                        .font(.system(size: 30, weight: .heavy).monospacedDigit())
                        .foregroundStyle(Color(red: 0.14, green: 0.08, blue: 0.18))
                    Text("+12% vs last month")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.8), in: Capsule())
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.98, green: 0.91, blue: 0.98), Color(red: 1.0, green: 0.96, blue: 0.88)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            )
        }
    }

    // Round 2 Hybrid Card (ChatGPT icon + clean sans font + compact growth pill)
    private func cardHybridDemo(elevated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color(red: 0.06, green: 0.64, blue: 0.50)).frame(width: 16, height: 16)
                    Image(systemName: "sparkles")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text("ChatGPT AI Visibility")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.28, green: 0.31, blue: 0.36))
                Spacer()
                Text("+6.4%")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.06, green: 0.64, blue: 0.50).opacity(0.12), in: Capsule())
            }
            Text("42.8%")
                .font(.system(size: 24, weight: .bold).monospacedDigit())
                .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
            Text("Cited in 18 of 42 tracked buyer prompts")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: elevated ? 12 : 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: elevated ? 12 : 10, style: .continuous)
                .strokeBorder(elevated ? Color.black.opacity(0.05) : Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1)
        )
        .shadow(color: elevated ? Color.black.opacity(0.07) : .clear, radius: elevated ? 8 : 0, y: elevated ? 3 : 0)
    }

    // Round 2 Semi-Compact Clean-Font Table
    private func tableSemiCompactDemo(withPills: Bool) -> some View {
        let items: [(String, String, String)] = [
            ("Acme Analytics", "46.2%", "#1"),
            ("PulseHub", "31.8%", "#2"),
            ("New Rival", "-", "-"),
        ]
        return VStack(spacing: 0) {
            HStack {
                Text("Brand")
                Spacer()
                Text("Visibility").frame(width: 68, alignment: .trailing)
                Text("Rank").frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(red: 0.97, green: 0.97, blue: 0.98))

            ForEach(Array(items.enumerated()), id: \.offset) { _, row in
                Divider()
                HStack {
                    Text(row.0)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.11))
                    Spacer()
                    if withPills && row.1 != "-" {
                        Text(row.1)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.06, green: 0.64, blue: 0.50).opacity(0.11), in: Capsule())
                            .foregroundStyle(Color(red: 0.05, green: 0.50, blue: 0.39))
                            .frame(width: 68, alignment: .trailing)
                    } else {
                        Text(row.1)
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(row.1 == "-" ? Color.gray : Color(red: 0.10, green: 0.10, blue: 0.11))
                            .frame(width: 68, alignment: .trailing)
                    }
                    Text(row.2)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7.5)
                .background(Color.white)
            }
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    // Round 2 Active Spinner + Narrated Progress Hybrid
    private func loaderHybridDemo(withBar: Bool) -> some View {
        let stages = ["Scanning 142 prompts...", "Verifying live citations...", "Ready: 18 high-intent threads"]
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stages[min(loadingStage, stages.count - 1)])
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.11))
                    Text("Checking ChatGPT, Gemini, and Perplexity live")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(red: 0.45, green: 0.48, blue: 0.53))
                }
                Spacer()
            }
            if withBar {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.07))
                        Capsule()
                            .fill(Color(red: 0.18, green: 0.43, blue: 0.92))
                            .frame(width: geo.size.width * (loadingStage == 0 ? 0.30 : (loadingStage == 1 ? 0.68 : 1.0)))
                            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.35), value: loadingStage)
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    // MARK: - Website Inspiration Mini-Component Previews

    private var webHeroSplitDemo: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("AI SEARCH VISIBILITY")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.70, green: 0.32, blue: 0.70))
                Text("See how AI ranks your clients")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text("Start Free")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.09, green: 0.09, blue: 0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("Live Demo")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.25, green: 0.27, blue: 0.31))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(red: 0.86, green: 0.87, blue: 0.90), lineWidth: 1))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 0.06, green: 0.64, blue: 0.50)).frame(width: 7, height: 7)
                    Text("ChatGPT")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.35, green: 0.38, blue: 0.43))
                    Spacer()
                    Text("+11%")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
                }
                Text("54.2%")
                    .font(.system(size: 19, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                HStack(spacing: 3) {
                    ForEach([0.45, 0.62, 0.58, 0.80, 1.0], id: \.self) { h in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: 0.12, green: 0.12, blue: 0.14).opacity(h == 1.0 ? 0.85 : 0.18))
                            .frame(width: 12, height: CGFloat(h * 22))
                    }
                }
                .frame(height: 22, alignment: .bottom)
            }
            .padding(9)
            .frame(width: 118, alignment: .leading)
            .background(Color(red: 0.98, green: 0.98, blue: 0.99), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    private var webHeroCenteredDemo: some View {
        VStack(spacing: 8) {
            Text("Track every AI citation for your brand")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                .multilineTextAlignment(.center)
            Text("Drop a domain to see ChatGPT, Gemini, and Perplexity share in 15s.")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(red: 0.44, green: 0.47, blue: 0.52))
                .multilineTextAlignment(.center)
            HStack(spacing: 6) {
                Text("yourbrand.com")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Color(red: 0.52, green: 0.55, blue: 0.60))
                Spacer()
                Text("Check Free ->")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(red: 0.09, green: 0.09, blue: 0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .background(Color(red: 0.98, green: 0.98, blue: 0.99), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.84, green: 0.86, blue: 0.89), lineWidth: 1))
        }
        .padding(13)
        .frame(maxWidth: .infinity)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    private var webPricingSliderDemo: some View {
        let tiers = [("50 prompts", "$100/mo"), ("150 prompts", "$240/mo"), ("400 prompts", "$490/mo")]
        let picked = tiers[min(activeTab, tiers.count - 1)]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PAY FOR PROMPTS, ZERO SEAT FEES")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                Spacer()
                Text(picked.1)
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
            }
            HStack(spacing: 4) {
                ForEach(Array(tiers.enumerated()), id: \.offset) { idx, t in
                    Button {
                        activeTab = idx
                    } label: {
                        Text(t.0)
                            .font(.system(size: 10, weight: activeTab == idx ? .bold : .medium))
                            .foregroundStyle(activeTab == idx ? .white : Color(red: 0.34, green: 0.37, blue: 0.42))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(activeTab == idx ? Color(red: 0.09, green: 0.09, blue: 0.10) : Color(red: 0.96, green: 0.97, blue: 0.98), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Unlimited team & client logins · White-label included")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    private var webPricingMatrixDemo: some View {
        let cols = [("Starter", "$100", false), ("Agency", "$240", true), ("Scale", "$490", false)]
        return HStack(spacing: 6) {
            ForEach(cols, id: \.0) { name, price, featured in
                VStack(alignment: .leading, spacing: 5) {
                    Text(name)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(featured ? Color(red: 0.08, green: 0.08, blue: 0.09) : Color(red: 0.35, green: 0.38, blue: 0.43))
                    Text(price)
                        .font(.system(size: 16, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                    Text(featured ? "Most Popular" : "Per month")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(featured ? Color(red: 0.06, green: 0.64, blue: 0.50) : Color(red: 0.50, green: 0.53, blue: 0.58))
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(featured ? Color(red: 0.97, green: 0.99, blue: 0.98) : Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(featured ? Color(red: 0.06, green: 0.64, blue: 0.50) : Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: featured ? 1.5 : 1)
                )
            }
        }
    }

    private var webComparisonGridDemo: some View {
        let rows: [(String, String, String)] = [
            ("Beacon Care", "$218/mo", "Flexible"),
            ("Sedera", "$249/mo", "Family"),
            ("CrowdHealth", "$195/mo", "Cash-pay"),
        ]
        return VStack(spacing: 0) {
            HStack {
                Text("PROVIDER")
                Spacer()
                Text("CONTRIBUTION").frame(width: 78, alignment: .trailing)
                Text("BEST FOR").frame(width: 60, alignment: .trailing)
            }
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .foregroundStyle(Color(red: 0.45, green: 0.48, blue: 0.53))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(red: 0.97, green: 0.97, blue: 0.98))

            ForEach(Array(rows.enumerated()), id: \.offset) { idx, r in
                Divider()
                HStack {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(idx == 0 ? Color(red: 0.06, green: 0.64, blue: 0.50) : Color(red: 0.72, green: 0.75, blue: 0.80))
                            .frame(width: 7, height: 7)
                        Text(r.0)
                            .font(.system(size: 11.5, weight: idx == 0 ? .bold : .medium))
                            .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
                    }
                    Spacer()
                    Text(r.1)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.11))
                        .frame(width: 78, alignment: .trailing)
                    Text(r.2)
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(idx == 0 ? Color(red: 0.06, green: 0.64, blue: 0.50).opacity(0.12) : Color(red: 0.95, green: 0.96, blue: 0.97), in: Capsule())
                        .foregroundStyle(idx == 0 ? Color(red: 0.05, green: 0.50, blue: 0.39) : Color(red: 0.38, green: 0.41, blue: 0.46))
                        .frame(width: 60, alignment: .trailing)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .background(Color.white)
            }
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    private var webComparisonEditorialDemo: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text("01 · TOP PICK FOR SELF-EMPLOYED")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.70, green: 0.19, blue: 0.04))
                Text("Beacon Care: Transparent monthly contribution with telehealth included")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.09, green: 0.09, blue: 0.10))
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                Text("02 · RUNNER UP FOR LARGE FAMILIES")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(red: 0.42, green: 0.45, blue: 0.50))
                Text("Sedera: Broad community track record with tiered IUA options")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(red: 0.25, green: 0.27, blue: 0.31))
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.97, green: 0.97, blue: 0.96), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.90, green: 0.90, blue: 0.89), lineWidth: 1))
        }
    }

    private var webProofMetricLogosDemo: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                ForEach(["ACME", "NORTHSTAR", "BEACON", "MERIDIAN"], id: \.self) { brand in
                    Text(brand)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.48, green: 0.51, blue: 0.56))
                }
            }
            Divider()
            HStack(spacing: 8) {
                ForEach([("420+", "Agencies"), ("1.8M", "Prompts / mo"), ("94.1%", "Stick rate")], id: \.0) { stat, lbl in
                    VStack(spacing: 2) {
                        Text(stat)
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.09))
                        Text(lbl)
                            .font(.system(size: 9.5))
                            .foregroundStyle(Color(red: 0.46, green: 0.49, blue: 0.54))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }

    private var webProofFounderQuoteDemo: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\"We replaced 3 spreadsheets with Acme Analytics and closed 4 agency retainers in our first month using the live citation share view.\"")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(red: 0.12, green: 0.13, blue: 0.15))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(red: 0.14, green: 0.15, blue: 0.18))
                    .frame(width: 22, height: 22)
                    .overlay(Text("RH").font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Rich H. · Head of SEO, Clearer.io")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.10, green: 0.10, blue: 0.11))
                    Text("Verified agency customer since 2025")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(red: 0.46, green: 0.49, blue: 0.54))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(red: 0.89, green: 0.90, blue: 0.92), lineWidth: 1))
    }
}

// MARK: - Authentic Email / Slack / Editorial Copy Preview Card

struct V2MessageToneCardDemo: View {
    let message: V2MessagePreview

    private var isSlack: Bool {
        message.channel.lowercased() == "slack"
    }

    private var isArticle: Bool {
        let low = message.channel.lowercased()
        return low == "article" || low == "content" || low == "brief"
    }

    private var iconName: String {
        if isSlack { return "number" }
        if isArticle { return "doc.richtext.fill" }
        return "envelope.fill"
    }

    private var iconColor: Color {
        if isSlack { return V2Theme.revisionOrange }
        if isArticle { return Color(red: 0.25, green: 0.42, blue: 0.90) }
        return V2Theme.focusBlue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(iconColor)
                Text(message.headerTo)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(message.senderNote)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(V2Theme.textTertiary)
                    .lineLimit(1)
            }

            if let subject = message.subject, !subject.isEmpty {
                Text(subject)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)
            }

            Divider()

            Text(message.body)
                .font(.system(size: 12))
                .foregroundStyle(V2Theme.textPrimary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
        .background(V2Theme.surfaceRaised.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }
}
