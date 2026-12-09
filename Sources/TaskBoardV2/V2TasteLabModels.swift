import Foundation
import SwiftUI

// MARK: - Design & Voice Taste Lab Models (A/B Visual Component + Motion + Email/Slack Tone Picker)

enum V2TasteDomain: String, CaseIterable, Codable, Hashable, Sendable {
    case visualUI
    case websiteInspiration
    case motion
    case contentWriting
    case emailTone
    case slackTone

    var label: String {
        switch self {
        case .visualUI: return "Visual UI"
        case .websiteInspiration: return "Website Inspo"
        case .motion: return "Motion"
        case .contentWriting: return "Content Writing"
        case .emailTone: return "Email Voice"
        case .slackTone: return "Slack Tone"
        }
    }

    var systemImage: String {
        switch self {
        case .visualUI: return "square.grid.2x2.fill"
        case .websiteInspiration: return "safari.fill"
        case .motion: return "waveform.path.ecg"
        case .contentWriting: return "doc.richtext.fill"
        case .emailTone: return "envelope.open.fill"
        case .slackTone: return "bubble.left.and.bubble.right.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .visualUI: return V2Theme.focusBlue
        case .websiteInspiration: return Color(red: 0.06, green: 0.62, blue: 0.48)
        case .motion: return Color(red: 0.65, green: 0.42, blue: 0.98)
        case .contentWriting: return Color(red: 0.25, green: 0.42, blue: 0.90)
        case .emailTone: return V2Theme.doneGreen
        case .slackTone: return V2Theme.revisionOrange
        }
    }
}

enum V2VisualDemoID: String, Codable, Hashable, Sendable {
    // Card surfaces & elevation (Acme Analytics AIM / Swiss vs Soft Elevated)
    case cardSwissFlat
    case cardSoftElevated
    // Callout / alert blocks (4-sided crisp card vs 3px left accent stripe)
    case calloutFourSided
    case calloutLeftStripe
    // Motion curves (live animated ease-out vs playful spring bounce)
    case motionCrispEaseOut
    case motionBouncySpring
    // Tab switching & loading (instant tab + narrated stage vs sliding + spinner)
    case loadingNarratedInstant
    case loadingSpinnerSlide
    // Table density (operator dense tabular-nums vs spacious pill rows)
    case tableOperatorDense
    case tableSpaciousCards
    // Surface palette mood (Swiss pure white + rust vs warm paper terracotta/amber)
    case paletteSwissWhite
    case paletteWarmEditorial
    // Active nav / selection state (neutral grey + thin brand pill vs saturated accent fill)
    case navNeutralPill
    case navSaturatedFill
    // KPI stat card grammar (compact tabular metric vs hero gradient tile)
    case kpiCompactTabular
    case kpiHeroGradient
    // Round 2 Adaptive Calibration (tailored directly from Your Round 1 Taste Lab "Why" notes!)
    case cardHybridChatGPTFavicon
    case cardHybridRoundedSwiss
    case tableSemiCompactClean
    case tableSemiCompactPill
    case loaderSpinnerNarrated
    case loaderProgressNarrated
    // Website Inspiration (real high-converting SaaS & editorial patterns)
    case webHeroSplitProduct
    case webHeroCenteredInput
    case webPricingSliderCards
    case webPricingChecklistMatrix
    case webComparisonVerdictGrid
    case webComparisonEditorialBands
    case webProofMetricLogos
    case webProofFounderQuote
}

struct V2MessagePreview: Codable, Hashable, Sendable {
    let channel: String       // "Email", "Slack", or "Article"
    let headerTo: String      // e.g. "Taylor Morgan <taylor@acmestaff.example>" or "#acme-acmestaff"
    let subject: String?      // nil for Slack
    let body: String
    let senderNote: String    // e.g. "From alex@example.com" or "Slack DM"
}

enum V2ABPreviewKind: Codable, Hashable, Sendable {
    case visual(V2VisualDemoID)
    case message(V2MessagePreview)
}

struct V2ABOption: Identifiable, Codable, Hashable, Sendable {
    let side: String          // "A" or "B"
    let title: String
    let subtitle: String
    let tokenTags: [String]
    let derivedRule: String
    let preview: V2ABPreviewKind

    var id: String { "\(side)-\(title)" }
}

struct V2ABComparison: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let domain: V2TasteDomain
    let axis: String
    let prompt: String
    let whyItMatters: String
    let quickReasons: [String]
    let optionA: V2ABOption
    let optionB: V2ABOption
}

struct V2ABVote: Codable, Equatable, Sendable {
    let comparisonID: String
    let domain: V2TasteDomain
    let axis: String
    let chosenSide: String    // "A" or "B"
    let chosenTitle: String
    let derivedRule: String
    let whyNote: String
    let votedAt: String
}

struct V2TasteLabPersistencePayload: Codable, Equatable, Sendable {
    let version: Int
    let updatedAt: String
    let votes: [String: V2ABVote]
    let customComparisons: [V2ABComparison]?
}

// MARK: - Curated Deck (Grounded in Acme Analytics, SignalOps, Summit Co Swiss & VOICE-GUIDE)

enum V2TasteLabCatalog {
    static let all: [V2ABComparison] = [
        // 1. Card Surface & Elevation
        V2ABComparison(
            id: "ui-card-surface",
            domain: .visualUI,
            axis: "Card Surface & Elevation",
            prompt: "Which card treatment feels sharpest for dashboards and client reports?",
            whyItMatters: "Controls how every future HTML audit, Acme Analytics panel, and SignalOps report frames metrics and findings.",
            quickReasons: ["Cleaner & sharper", "Less visual noise", "Feels more modern", "Better hierarchy"],
            optionA: V2ABOption(
                side: "A",
                title: "Swiss / AIM Flat Hairline",
                subtitle: "Pure #FFFFFF card, 1px #E4E6EA crisp border, 8px radius, zero drop shadow.",
                tokenTags: ["#FFFFFF", "1px #E4E6EA", "8px radius", "0 shadow"],
                derivedRule: "Default to crisp flat white cards with 1px neutral hairline borders (#E4E6EA / #D8D8D8), 8px radius, and zero drop shadows.",
                preview: .visual(.cardSwissFlat)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Soft Elevated Card",
                subtitle: "14px rounded surface with soft layered shadow and subtle hover lift.",
                tokenTags: ["#FFFFFF", "14px radius", "soft shadow", "-2px hover"],
                derivedRule: "Use soft elevated cards with 12-14px radius, subtle ambient shadow, and gentle -2px hover lift for interactive surfaces.",
                preview: .visual(.cardSoftElevated)
            )
        ),

        // 2. Callout / Insight Framing
        V2ABComparison(
            id: "ui-callout-style",
            domain: .visualUI,
            axis: "Callout & Insight Block",
            prompt: "How should key takeaways and warnings be framed inside reports and apps?",
            whyItMatters: "Ensures agents never ship generic AI-looking callout styling you dislike.",
            quickReasons: ["Not vibe-coded", "Easier to scan", "Better visual balance", "Cleaner borders"],
            optionA: V2ABOption(
                side: "A",
                title: "4-Sided Bordered Card + Soft Tint",
                subtitle: "Even 1px border on all 4 sides, crisp icon + bold lead-in, subtle tint.",
                tokenTags: ["4-sided 1px", "soft tint", "icon + lead"],
                derivedRule: "Frame callouts and insights as clean 4-sided 1px bordered cards with an icon + bold lead-in and subtle background tint. NEVER use decorative 3px left accent bars.",
                preview: .visual(.calloutFourSided)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Left Accent Stripe Callout",
                subtitle: "3px solid left vertical bar with tinted fill and open edges.",
                tokenTags: ["3px left bar", "accent fill"],
                derivedRule: "Use a 3px left-edge accent stripe callout block to emphasize warnings and key findings.",
                preview: .visual(.calloutLeftStripe)
            )
        ),

        // 3. Motion Curve & Micro-Interactions (LIVE ANIMATED)
        V2ABComparison(
            id: "motion-curve-feel",
            domain: .motion,
            axis: "Motion Curve & Reveal Feel",
            prompt: "Tap Replay and pick which animation physics feels right for your products.",
            whyItMatters: "Locks in the exact cubic-bezier / spring timing tokens agents use in Acme Analytics, SignalOps, and interactive previews.",
            quickReasons: ["More authoritative", "Zero gimmick bounce", "Feels snappier", "Feels more alive"],
            optionA: V2ABOption(
                side: "A",
                title: "Crisp Ease-Out (Acme / SignalOps)",
                subtitle: "cubic-bezier(0.22, 1, 0.36, 1), 0.42s fade + 12px rise, zero overshoot.",
                tokenTags: ["ease-out", "0.42s", "60ms stagger", "0 bounce"],
                derivedRule: "Use calm, authoritative ease-out motion (cubic-bezier(0.22, 1, 0.36, 1), ~0.4-0.5s fade + subtle rise, 60ms stagger, active scale 0.98) with zero playful spring bounce on brand surfaces.",
                preview: .visual(.motionCrispEaseOut)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Playful Spring Physics",
                subtitle: "Spring response 0.46, damping 0.56 with tactile overshoot & pop.",
                tokenTags: ["spring", "overshoot", "playful"],
                derivedRule: "Use energetic spring physics with subtle overshoot on card entrances and button feedback.",
                preview: .visual(.motionBouncySpring)
            )
        ),

        // 4. Tab Switching & Loading State (LIVE INTERACTIVE)
        V2ABComparison(
            id: "motion-tabs-loading",
            domain: .motion,
            axis: "Tab Switching & Async Loading",
            prompt: "Click the tabs inside both previews: which transition and loading style do you prefer?",
            whyItMatters: "Guides how agents build multi-tab audit dashboards (like 8-tab Reddit audits) and live API loaders.",
            quickReasons: ["Instant feels faster", "Narrated loader builds trust", "Less motion fatigue", "Like smooth transitions"],
            optionA: V2ABOption(
                side: "A",
                title: "Instant Calm Tabs + Narrated Progress",
                subtitle: "0ms crisp tab switch + live stage narration shimmer bar instead of blind spinners.",
                tokenTags: ["0ms tab swap", "narrated steps", "calm UX"],
                derivedRule: "Keep tab switching instant (0ms, zero sliding lag) and replace blind spinners with narrated stage-by-stage progress text and subtle shimmer.",
                preview: .visual(.loadingNarratedInstant)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Animated Sliding Pill + Spinner",
                subtitle: "Animated tab slide transition paired with centered spinning loader.",
                tokenTags: ["animated slide", "spinner"],
                derivedRule: "Use smooth animated tab transitions with standard centered activity spinners during loading.",
                preview: .visual(.loadingSpinnerSlide)
            )
        ),

        // 5. Data Table Density & Formatting
        V2ABComparison(
            id: "ui-table-density",
            domain: .visualUI,
            axis: "Data Table Density & Empty Values",
            prompt: "Which table style should agents default to for AI visibility, SEO, and Reddit data?",
            whyItMatters: "Tables are the core of Acme Analytics, SignalOps, and client SEO/GEO reports.",
            quickReasons: ["Scans way faster", "Honest dash vs fake 0%", "Better density", "More breathing room"],
            optionA: V2ABOption(
                side: "A",
                title: "Operator Dense (Tabular + Honest Dash)",
                subtitle: "12px crisp rows, tabular-nums, hover tint, single-line units, '-' for missing data.",
                tokenTags: ["12px dense", "tabular-nums", "'-' empty", "nowrap"],
                derivedRule: "Use dense operator tables (12px cells, muted uppercase headers, tabular-nums, nowrap on number+unit, real brand favicons, and '-' for missing data instead of fake 0%).",
                preview: .visual(.tableOperatorDense)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Spacious Pill Cards",
                subtitle: "14px roomy rows with thick padding, rounded colored badges, and '0%' defaults.",
                tokenTags: ["14px roomy", "pill badges", "high padding"],
                derivedRule: "Use spacious padded table rows with prominent colored pill tags and generous vertical breathing room.",
                preview: .visual(.tableSpaciousCards)
            )
        ),

        // 6. Surface Palette & Editorial Mood
        V2ABComparison(
            id: "ui-surface-palette",
            domain: .visualUI,
            axis: "Report & Landing Page Palette Mood",
            prompt: "When building a client audit or comparison page, which base mood hits hardest?",
            whyItMatters: "Sets the default color system for new ChatGPT Site previews, audits, and decks.",
            quickReasons: ["Ultra-clean Swiss look", "Warm editorial feel", "Stronger contrast", "More distinctive"],
            optionA: V2ABOption(
                side: "A",
                title: "Swiss Pure White + Rust Accent",
                subtitle: "#FFFFFF canvas, #111111 ink, #D8D8D8 structural grid, #B3300A rust accent.",
                tokenTags: ["#FFFFFF", "#111111", "#B3300A", "3px sharp"],
                derivedRule: "Prefer the Swiss-Editorial palette for client HTML reports: pure #FFFFFF background, #111111 ink, #D8D8D8 1px grid rules, mono uppercase eyebrows, and one sharp accent (#B3300A).",
                preview: .visual(.paletteSwissWhite)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Warm Paper + Terracotta / Amber",
                subtitle: "#F8F7F5 warm paper canvas, #FFFFFF tiles, #C2622A terracotta / #F9A600 amber.",
                tokenTags: ["#F8F7F5", "#1A1918", "#C2622A", "10px soft"],
                derivedRule: "Prefer the Warm Editorial palette: #F8F7F5 warm paper canvas, #FFFFFF surface tiles, #1A1918 charcoal ink, and muted terracotta (#C2622A) or amber accents.",
                preview: .visual(.paletteWarmEditorial)
            )
        ),

        // 7. Active Navigation & Selection State
        V2ABComparison(
            id: "ui-nav-selection",
            domain: .visualUI,
            axis: "Active Sidebar & Row Selection",
            prompt: "How should selected rows and active navigation items be highlighted?",
            whyItMatters: "Controls how rationed vs loud your brand accent color appears across apps.",
            quickReasons: ["Accent feels earned", "Less cluttered", "Easier on the eyes", "Stronger active state"],
            optionA: V2ABOption(
                side: "A",
                title: "Neutral Soft Fill + Crisp 3x16 Pill",
                subtitle: "Subtle #F4F4F5 surface highlight with a tiny brand accent indicator pill.",
                tokenTags: ["neutral fill", "3x16 pill", "rationed accent"],
                derivedRule: "Use soft neutral grey (#F4F4F5 / #F1F2F4) for active/hover sidebar and table rows with a small crisp accent indicator; never flood whole rows with saturated brand color.",
                preview: .visual(.navNeutralPill)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Full Saturated Brand Fill",
                subtitle: "Solid purple/orange pill background with white text for selected nav item.",
                tokenTags: ["solid fill", "high contrast"],
                derivedRule: "Use a full solid brand-color fill with inverted white text for active navigation items.",
                preview: .visual(.navSaturatedFill)
            )
        ),

        // 8. KPI Stat Card Grammar
        V2ABComparison(
            id: "ui-kpi-grammar",
            domain: .visualUI,
            axis: "KPI Stat Tile Density",
            prompt: "Which KPI card packs the right signal-to-noise ratio?",
            whyItMatters: "Stops agents from wasting vertical space with oversized gradient KPI boxes.",
            quickReasons: ["Zero dead whitespace", "Equal-height neatness", "Higher info density", "More visual punch"],
            optionA: V2ABOption(
                side: "A",
                title: "Compact Micro-Label + Tabular Value",
                subtitle: "10px uppercase eyebrow, 26px tabular-nums figure, 1 crisp comparison line.",
                tokenTags: ["compact", "tabular-nums", "0 dead space"],
                derivedRule: "Build KPI stat tiles compactly: 10-11px uppercase eyebrow, bold tabular-nums figure, single context line, equal sibling heights, and zero decorative gradient bloat.",
                preview: .visual(.kpiCompactTabular)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Hero Gradient Glow Tile",
                subtitle: "Oversized padded card with soft gradient wash and floating badge.",
                tokenTags: ["gradient wash", "large padding", "hero tile"],
                derivedRule: "Use spacious hero KPI cards with soft brand gradient washes and prominent delta pills.",
                preview: .visual(.kpiHeroGradient)
            )
        ),

        // 9. Email Voice: Trial Onboarding / First Reply
        V2ABComparison(
            id: "email-trial-reply",
            domain: .emailTone,
            axis: "New Trial User Reply",
            prompt: "A trial user replies asking how to get started. Which email sounds more like you?",
            whyItMatters: "Calibrates Customer Success & Account Manager first-reply drafts.",
            quickReasons: ["Sounds like me", "Direct concrete ask", "Right length", "Too formal / robotic"],
            optionA: V2ABOption(
                side: "A",
                title: "Short Founder Note + Concrete Ask",
                subtitle: "3 lines, warm contraction, asks for brand/goal so you set it up for them.",
                tokenTags: ["3 lines", "concrete ask", "human"],
                derivedRule: "On trial setup emails, keep it to 2-4 warm sentences and ask directly for their brand URL or main goal so we can configure it for them (no bloated onboarding essays).",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Sarah Chen <sarah@northstar.example>",
                    subject: "Re: Getting started with Acme Analytics",
                    body: "Hey Sarah,\n\nGlad to have you in Acme Analytics! Happy to get your workspace dialed in for you.\n\nJust reply with your main brand URL and 2-3 competitors you care most about, and I'll load your first prompts today.\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Structured Walkthrough + Calendar Link",
                subtitle: "Polite structured overview with bulleted links and optional intro call.",
                tokenTags: ["structured", "links + call", "formal"],
                derivedRule: "On trial setup emails, send a structured bulleted overview with help-center links and an invite to book an onboarding walkthrough call.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Sarah Chen <sarah@northstar.example>",
                    subject: "Re: Getting started with Acme Analytics",
                    body: "Hi Sarah,\n\nThank you for reaching out and welcome to Acme Analytics. To help you get the most value from your trial, here are the best next steps:\n\n1. Add your primary brand domain in Settings\n2. Review our Getting Started guide and tutorials\n3. Book a 15-minute walkthrough if you would like a guided tour\n\nPlease let me know if any questions come up.\n\nBest regards,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // 10. Email Voice: Warm 48h Follow-Up
        V2ABComparison(
            id: "email-followup-nudge",
            domain: .emailTone,
            axis: "Warm Follow-Up Nudge",
            prompt: "A warm prospect went quiet for 3 days after seeing a proposal. Which nudge do you send?",
            whyItMatters: "Sets the exact bump tone for Sales Rep and Account Manager follow-ups.",
            quickReasons: ["Zero corporate fluff", "Easy to reply to", "Right warmth", "Better context reminder"],
            optionA: V2ABOption(
                side: "A",
                title: "2-Line Zero-Fluff Check-In",
                subtitle: "Human, low-pressure, skips 'just circling back', offers 1 concrete next step.",
                tokenTags: ["2 lines", "no filler", "low pressure"],
                derivedRule: "For warm follow-ups, write 2 short human lines without 'circling back' or 'touching base', and offer one concrete low-friction option.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Mark Ellis <mark@meridian.example>",
                    subject: "Re: Acme Analytics agency plan",
                    body: "Hey Mark,\n\nWanted to check if you had a chance to look over the numbers, or if anything needs adjusting on the scope?\n\nHappy to tweak the prompt volume if that makes the starter tier easier to test first.\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Recap + Time-Slot Pitch",
                subtitle: "Re-summarizes the value and proposes two concrete calendar times.",
                tokenTags: ["value recap", "2 time slots"],
                derivedRule: "For warm follow-ups, briefly restate the key benefit and propose two concrete times for a quick 10-minute call.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Mark Ellis <mark@meridian.example>",
                    subject: "Re: Acme Analytics agency plan",
                    body: "Hi Mark,\n\nHope your week is going well! Just following up on the agency proposal we shared earlier this week (white-label reporting + flexible pay-for-what-you-track pricing).\n\nWould Thursday at 2pm or Friday morning work for a quick 10-minute chat to answer any questions?\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // 11. Email Voice: Firm Vendor / Billing Pushback
        V2ABComparison(
            id: "email-firm-pushback",
            domain: .emailTone,
            axis: "Firm Vendor / Billing Pushback",
            prompt: "A vendor missed deliverables or overbilled. Which tone matches how you handle pushback?",
            whyItMatters: "Guides Chief of Staff, Partnerships Manager, and Account Manager when holding people accountable.",
            quickReasons: ["Direct & factual", "Clear exact ask", "Firm without drama", "Prefer softer opening"],
            optionA: V2ABOption(
                side: "A",
                title: "Crisp Factual Gap + Exact Fix",
                subtitle: "Zero fluff: states the gap, exact amount/deliverable, and clear resolution requested.",
                tokenTags: ["factual", "exact fix", "firm & calm"],
                derivedRule: "On vendor or billing pushback, stay calm and direct: state the exact factual gap, the exact dollar/deliverable discrepancy, and the exact fix needed in under 5 lines.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Alex Rivera <alex@partnermedia.example>",
                    subject: "Re: November placement invoice",
                    body: "Hey Alex,\n\nJust checked the live links before paying the $1,200 invoice. Two of the four placements are still nofollow and the third hasn't been indexed yet.\n\nCan you update those two to dofollow and confirm once all four are live? I'll settle the invoice right after.\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Diplomatic Soft Cushion",
                subtitle: "Appreciation opener + gentle request to review when convenient.",
                tokenTags: ["soft cushion", "diplomatic"],
                derivedRule: "On vendor pushback, open with appreciation for the partnership and frame discrepancies gently as a quick clarification.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Alex Rivera <alex@partnermedia.example>",
                    subject: "Re: November placement invoice",
                    body: "Hi Alex,\n\nThanks so much for sending over the invoice and for all the hard work this month! Before we process payment, I noticed a couple of small things on our link check that might be worth double-checking when you get a moment (a couple of links looked nofollow on our end).\n\nLet me know what you see on your side and we'll get this squared away.\n\nBest,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // 12. Email Voice: Cold Outbound CTA
        V2ABComparison(
            id: "email-cold-cta",
            domain: .emailTone,
            axis: "Cold Agency Outbound Style",
            prompt: "For midsize agency cold outreach, which closer do you want Sales Rep drafting?",
            whyItMatters: "Sets the standard CTA pattern across Apollo sequences and cold prospect drafts.",
            quickReasons: ["Zero friction CTA", "No spammy pitch", "Feels founder-to-founder", "Want direct call ask"],
            optionA: V2ABOption(
                side: "A",
                title: "Zero-Friction Audit / Trial Offer",
                subtitle: "No calendar pitch; offers a quick free look or no-card trial link.",
                tokenTags: ["no call ask", "no-card trial", "3 lines"],
                derivedRule: "In cold agency outreach, never pitch a 15-minute call on email 1; keep it 3-4 lines, founder-to-founder, and offer a zero-friction no-card trial or quick brand visibility snapshot.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Chris Nolan <chris@apexco.example>",
                    subject: "AI visibility tracking for Apex clients",
                    body: "Hey Chris,\n\nSaw Apex works with a few multi-location healthcare brands. Quick question: are clients asking yet how often ChatGPT and Gemini mention them vs competitors?\n\nBuilt Acme Analytics for agencies (white-label from $100/mo, no seat fees). Happy to send a quick snapshot for one of your clients or drop a no-card trial link if useful.\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Feature List + 15-Min Demo Ask",
                subtitle: "Highlights key capabilities with bullets and asks for a brief demo call.",
                tokenTags: ["feature bullets", "demo CTA"],
                derivedRule: "In cold agency outreach, include 3 concise capability bullets and ask directly for a 15-minute demo call.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Chris Nolan <chris@apexco.example>",
                    subject: "Helping Apex SEO track AI Search visibility",
                    body: "Hi Chris,\n\nI'm Alex, founder of Acme Analytics. Agencies use us to monitor and grow client visibility across ChatGPT, Perplexity, and Gemini:\n\n- White-label client dashboards from $100/mo\n- Pay only for prompts tracked, zero seat limits\n- Citation & competitor gap reporting\n\nOpen to a quick 15-minute demo next week?\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // 13. Slack Tone: Client Connect Update
        V2ABComparison(
            id: "slack-client-update",
            domain: .slackTone,
            axis: "Client Slack Connect Reply",
            prompt: "Sharing a quick update or usage data in a client Slack channel. Which style feels natural?",
            whyItMatters: "Prevents agents from pasting stiff email-formatted blocks into Slack.",
            quickReasons: ["Feels like real Slack", "No email sign-off", "Scannable bullets", "Prefer more polish"],
            optionA: V2ABOption(
                side: "A",
                title: "Natural Casual Slack + Tight Bullets",
                subtitle: "No 'Thanks, Alex' sign-off, conversational opener, crisp 3-bullet facts.",
                tokenTags: ["no sign-off", "casual opener", "crisp facts"],
                derivedRule: "In client Slack channels/DMs, write naturally like real Slack (never add email sign-offs like 'Thanks, Alex'), open casually, and give verified numbers in 2-3 tight bullets.",
                preview: .message(V2MessagePreview(
                    channel: "Slack",
                    headerTo: "#acme-brightdesk",
                    subject: nil,
                    body: "Hey Sam! Pulled your team's last 30 days in Acme Analytics:\n• 4 active users on the Pulse project (most visits from Jordan + Claire)\n• 18 new prompts added last week, API key active\n• GSC connection looks stale since Nov 9, happy to get that re-linked whenever you want",
                    senderNote: "Slack Connect message"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Formal Summary Message",
                subtitle: "Structured heading with formal intro and closing sign-off.",
                tokenTags: ["structured", "formal close"],
                derivedRule: "In client Slack messages, use a formal structured update with a clear heading and closing sign-off.",
                preview: .message(V2MessagePreview(
                    channel: "Slack",
                    headerTo: "#acme-brightdesk",
                    subject: nil,
                    body: "Hi Sam,\n\nHere is a summary of your team's recent Acme Analytics account activity:\n\n1. Active Users: 4 seats logged in over the last 30 days\n2. Prompt Activity: 18 prompts added last week\n3. Integrations: Search Console last synced Nov 9\n\nPlease let me know if you need any further detail.\n\nThanks,\nAlex",
                    senderNote: "Slack Connect message"
                ))
            )
        ),

        // 14. Portuguese Client Tone (pt-PT)
        V2ABComparison(
            id: "email-pt-pt-tone",
            domain: .emailTone,
            axis: "Portuguese Client Tone (pt-PT)",
            prompt: "For Portuguese clients like UniK SEO, which pt-PT register feels most authentic?",
            whyItMatters: "Keeps agents strictly in natural European Portuguese (never pt-BR or stiff translations).",
            quickReasons: ["Natural pt-PT", "Right warmth", "Zero pt-BR drift", "Prefer formal register"],
            optionA: V2ABOption(
                side: "A",
                title: "Warm Natural pt-PT (Ola + Um abraco)",
                subtitle: "Direct European Portuguese, 'vossa equipa', warm 'Um abraco, Alex'.",
                tokenTags: ["pt-PT", "natural", "Um abraco"],
                derivedRule: "For Portuguese contacts, always write warm natural European Portuguese (pt-PT: 'Olá', 'a vossa equipa', 'Um abraço,\\nAlex'), never pt-BR phrasing or stiff corporate translations.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Claire Alex <claire@agency.example>",
                    subject: "Re: Formacao Acme Analytics",
                    body: "Olá Claire,\n\nTudo ótimo, obrigado! Para a vossa equipa arrancar rápido, temos o help center e os vídeos curtos aqui.\n\nSe quiserem uma sessão rápida de 25 min comigo na próxima semana para tirarmos dúvidas ao vivo, diz-me que dias dão melhor.\n\nUm abraço,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Formal Corporate Portuguese",
                subtitle: "Formal 'Cara Claire' / 'Com os melhores cumprimentos'.",
                tokenTags: ["formal pt-PT", "corporate"],
                derivedRule: "For Portuguese contacts, use formal corporate European Portuguese ('Cara/Caro', 'Com os melhores cumprimentos').",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Claire Alex <claire@agency.example>",
                    subject: "Re: Formacao Acme Analytics",
                    body: "Cara Claire,\n\nEspero que este email a encontre bem. Envio em anexo os recursos de formação disponíveis na plataforma Acme Analytics.\n\nCaso pretendam agendar uma sessão de formação dedicada para a equipa da UniK SEO, ficamos ao dispor para coordenar disponibilidade.\n\nCom os melhores cumprimentos,\nAlex Rivera",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // ROUND 2 ADAPTIVE CALIBRATION (Generated directly from Your Round 1 "Why" notes!)
        V2ABComparison(
            id: "r2-card-hybrid-chatgpt",
            domain: .visualUI,
            axis: "Round 2: Compact Card + Brand Favicon Hybrid",
            prompt: "Based on your Round 1 note ('B font + ChatGPT logo in front + more compact'), which hybrid nails it?",
            whyItMatters: "Fine-tunes the exact Acme Analytics & client dashboard card template down to radius, shadow, and favicon placement.",
            quickReasons: ["Exact sweet spot", "Crisp favicon + label", "Right compactness", "Prefer hairline border"],
            optionA: V2ABOption(
                side: "A",
                title: "Compact Soft Card + ChatGPT Logo",
                subtitle: "12px rounded white surface, subtle shadow, ChatGPT icon in front of 'AI Visibility', compact growth pill.",
                tokenTags: ["12px soft", "ChatGPT icon", "compact", "clean font"],
                derivedRule: "Use compact 12px soft-elevated white cards with clean sans typography, the model/brand favicon directly before the metric title (e.g. [ChatGPT icon] AI Visibility), and a compact green growth badge.",
                preview: .visual(.cardHybridChatGPTFavicon)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Rounded Swiss Pure-White Hairline",
                subtitle: "10px rounded pure #FFFFFF card, 1px #E4E6EA border (0 shadow), ChatGPT icon + crisp growth label.",
                tokenTags: ["10px hairline", "0 shadow", "ChatGPT icon"],
                derivedRule: "Use compact 10px rounded pure-white cards with 1px hairline border (zero shadow), brand favicon before the metric title, and a clean growth badge.",
                preview: .visual(.cardHybridRoundedSwiss)
            )
        ),
        V2ABComparison(
            id: "r2-table-semi-compact",
            domain: .visualUI,
            axis: "Round 2: Semi-Compact Table Typography",
            prompt: "From your note ('clean font/size on B, tiny bit more compact'), which table polish wins?",
            whyItMatters: "Locks in the exact row padding and visibility badge treatment for Acme Analytics & SignalOps tables.",
            quickReasons: ["Best readability", "Right row density", "Cleaner numbers", "Like colored pills"],
            optionA: V2ABOption(
                side: "A",
                title: "Semi-Compact Clean Font + Crisp Text",
                subtitle: "12.5px clean font, 8px row padding, tabular figures, honest '-' for missing data, zero pill clutter.",
                tokenTags: ["12.5px clean", "8px pad", "'-' empty"],
                derivedRule: "Use semi-compact tables (12.5px clean sans font, 8px vertical row padding, tabular-nums, honest '-' for missing data, crisp text without decorative pill clutter).",
                preview: .visual(.tableSemiCompactClean)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Semi-Compact Clean Font + Subtle Score Pills",
                subtitle: "Same 12.5px font and tighter 8px rows, with soft semantic pills highlighting scores.",
                tokenTags: ["12.5px clean", "8px pad", "soft pills"],
                derivedRule: "Use semi-compact tables (12.5px clean sans font, 8px vertical row padding, honest '-' for missing data) with subtle semantic pills on key score columns.",
                preview: .visual(.tableSemiCompactPill)
            )
        ),
        V2ABComparison(
            id: "r2-loader-hybrid",
            domain: .motion,
            axis: "Round 2: Active Spinner + Live Context",
            prompt: "You liked the animated spinner showing live work happening. Which loading combo feels best?",
            whyItMatters: "Defines the standard async loading component across TaskBoard, Acme Analytics, and SignalOps.",
            quickReasons: ["Clear live activity", "Spinner + exact step", "Feels trustworthy", "Cleaner minimal look"],
            optionA: V2ABOption(
                side: "A",
                title: "Active Spinner + Live Stage Narration",
                subtitle: "Animated spinner paired with specific live status ('Scanning 142 buyer prompts...').",
                tokenTags: ["spinner", "live stage text", "active feel"],
                derivedRule: "Pair an animated spinning activity indicator with specific stage-by-stage narration text so users always see live progress.",
                preview: .visual(.loaderSpinnerNarrated)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Spinner + Progress Bar Combo",
                subtitle: "Animated spinner + live step label + thin sleek progress bar underneath.",
                tokenTags: ["spinner", "progress bar", "stage text"],
                derivedRule: "Show an animated spinner, specific stage label, and thin sleek progress bar together for multi-step operations.",
                preview: .visual(.loaderProgressNarrated)
            )
        ),
        V2ABComparison(
            id: "r2-email-trial-hybrid",
            domain: .emailTone,
            axis: "Round 2: Trial Reply Sweet Spot",
            prompt: "Combining your Round 1 note (structured bullets + warm 'Hey' + ALWAYS 'Thanks, Alex'), pick the tighter balance:",
            whyItMatters: "Locks in the exact gold-standard Customer Success onboarding email template.",
            quickReasons: ["Exact founder voice", "Best bullet balance", "Right CTA warmth", "Even tighter is better"],
            optionA: V2ABOption(
                side: "A",
                title: "Warm Bullets + Optional 15-Min Walkthrough",
                subtitle: "Hey Sarah, 3 tight actionable bullets (help center + videos + optional walkthrough), 'Thanks,\\nAlex'.",
                tokenTags: ["Hey", "3 bullets", "Thanks, Alex"],
                derivedRule: "For inbound trial setup questions, open with 'Hey [Name],', give 3 tight structured bullets (setup step, help/video links, optional 15-min walkthrough), and ALWAYS sign off 'Thanks,\\nAlex'.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Sarah Chen <sarah@northstar.example>",
                    subject: "Re: Getting started with Acme Analytics",
                    body: "Hey Sarah,\n\nGlad to have you in Acme Analytics! Here's the quickest way to get value in your first 10 minutes:\n\n1. Add your main brand domain and 2-3 key competitors\n2. Check our short video tutorials: example.com/help-center/tutorials\n3. Happy to jump on a quick 15-min walkthrough if helpful - just say the word\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Done-For-You Offer + 2 Quick Links",
                subtitle: "Offers to load prompts for them directly + 2 quick bullets, 'Thanks,\\nAlex'.",
                tokenTags: ["done-for-you", "2 bullets", "Thanks, Alex"],
                derivedRule: "For inbound trial setup questions, lead by offering to load their first prompts for them plus 2 quick self-serve links, signing off 'Thanks,\\nAlex'.",
                preview: .message(V2MessagePreview(
                    channel: "Email",
                    headerTo: "Sarah Chen <sarah@northstar.example>",
                    subject: "Re: Getting started with Acme Analytics",
                    body: "Hey Sarah,\n\nWelcome to Acme Analytics! Two easy ways to get rolling:\n\n- Reply with your brand URL + top 3 competitors and I'll load your first prompts today\n- Or grab our 3-minute walkthrough here: example.com/help-center/tutorials\n\nThanks,\nAlex",
                    senderNote: "From alex@example.com"
                ))
            )
        ),

        // WEBSITE INSPIRATION (Real High-Converting Website Patterns)
        V2ABComparison(
            id: "web-hero-layout",
            domain: .websiteInspiration,
            axis: "Hero Layout: Split Product vs Centered Scanner",
            prompt: "When designing a SaaS or agency landing page (Acme Analytics, SignalOps, client pages), which hero wins above the fold?",
            whyItMatters: "Sets our default above-the-fold blueprint inspired by Linear/Ramp vs Ahrefs/Perplexity.",
            quickReasons: ["Instant product clarity", "Interactive input hooks faster", "Cleaner hierarchy", "Higher agency trust"],
            optionA: V2ABOption(
                side: "A",
                title: "Asymmetric Split Hero + Live Product Card (Ramp / Linear)",
                subtitle: "Left headline + 2 CTAs, right live UI metric preview card on pure white canvas.",
                tokenTags: ["50/50 split", "live UI card", "dual CTA"],
                derivedRule: "Use an asymmetric split hero above the fold: sharp left headline + primary/secondary CTA paired with a live compact UI preview card on the right.",
                preview: .visual(.webHeroSplitProduct)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Centered Headline + Instant Brand Input Bar (Ahrefs / Perplexity)",
                subtitle: "Focused center column with an inline domain/brand scanner input as the primary action.",
                tokenTags: ["centered", "inline input CTA", "zero clutter"],
                derivedRule: "Use a centered minimal hero built around an interactive inline domain/brand input bar so visitors try the product in 3 seconds.",
                preview: .visual(.webHeroCenteredInput)
            )
        ),
        V2ABComparison(
            id: "web-pricing-structure",
            domain: .websiteInspiration,
            axis: "Pricing Section: Interactive Slider vs Tier Matrix",
            prompt: "How do you prefer pricing presented for agency SaaS and client service pages?",
            whyItMatters: "Guides Web Engineer when revamping Acme Analytics pricing or client comparison pages.",
            quickReasons: ["Transparent usage feel", "Easier to compare plans", "Less friction", "More scannable"],
            optionA: V2ABOption(
                side: "A",
                title: "Transparent Usage Slider + Clean Cards (PostHog / Stripe)",
                subtitle: "Interactive prompt-volume selector updating monthly price live, zero hidden seat fees.",
                tokenTags: ["usage slider", "live price", "transparent"],
                derivedRule: "Lead pricing with transparent pay-for-what-you-track volume controls and crisp 10px hairline cards highlighting zero seat fees.",
                preview: .visual(.webPricingSliderCards)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "3-Column Classic Tier Grid (Linear / Vercel)",
                subtitle: "Fixed Starter / Agency / Scale columns with highlighted recommended middle tier.",
                tokenTags: ["3 columns", "recommended badge", "fixed tiers"],
                derivedRule: "Present pricing in a crisp 3-column fixed-tier grid (Starter / Agency / Scale) with one cleanly highlighted recommended tier.",
                preview: .visual(.webPricingChecklistMatrix)
            )
        ),
        V2ABComparison(
            id: "web-comparison-layout",
            domain: .websiteInspiration,
            axis: "Comparison & Money Page Structure",
            prompt: "For SEO/GEO 'X vs Y' pages (like Beacon Care, Northstar, MMG), which comparison layout looks sharper?",
            whyItMatters: "Defines the visual structure for every comparison/alternatives page our Content Writer and Web Engineer ship.",
            quickReasons: ["Faster buyer verdict", "Better for AI citations", "Cleaner logo headers", "Stronger editorial authority"],
            optionA: V2ABOption(
                side: "A",
                title: "Logo-Header Verdict Grid + Winner Chips (Ramp / NerdWallet)",
                subtitle: "Compact side-by-side table with real brand badges, exact numbers, and crisp Best-For tags.",
                tokenTags: ["logo headers", "exact numbers", "Best-For tags"],
                derivedRule: "Build comparison pages around a compact logo-header verdict matrix with verified numbers and explicit 'Best for' chips right under the opening answer.",
                preview: .visual(.webComparisonVerdictGrid)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Editorial Alternating Review Cards (Wirecutter / Stripe Docs)",
                subtitle: "Structured numbered review blocks alternating pure white and soft paper surfaces.",
                tokenTags: ["editorial blocks", "alternating bands", "deep context"],
                derivedRule: "Build comparison pages as structured numbered editorial review cards with alternating light surfaces and clear takeaway lines.",
                preview: .visual(.webComparisonEditorialBands)
            )
        ),
        V2ABComparison(
            id: "web-social-proof",
            domain: .websiteInspiration,
            axis: "Social Proof Bar: Hard Metrics vs Customer Quote",
            prompt: "Right below the hero, which credibility block makes you trust a site more?",
            whyItMatters: "Determines how Web Engineer builds trust sections across Acme Analytics, SignalOps, and client sites.",
            quickReasons: ["Hard proof beats fluff", "Compact & authoritative", "Human quote feels warmer", "Zero fake stock faces"],
            optionA: V2ABOption(
                side: "A",
                title: "Monochrome Logo Bar + 3 Hard Proof Metrics (Vercel / Mercury)",
                subtitle: "Tight horizontal strip with real customer logos and 3 verified tabular stats.",
                tokenTags: ["real logos", "3 hard metrics", "compact strip"],
                derivedRule: "Place a compact monochrome customer logo strip paired with 3 verified hard metrics directly under the hero instead of long testimonial carousels.",
                preview: .visual(.webProofMetricLogos)
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Focused Founder / Operator Pull-Quote Card (Linear)",
                subtitle: "One concrete outcome quote with named operator, company, and verified result.",
                tokenTags: ["single strong quote", "named operator", "result-led"],
                derivedRule: "Highlight one concrete, named operator quote with a verified outcome metric directly below the hero.",
                preview: .visual(.webProofFounderQuote)
            )
        ),

        // CONTENT WRITING (SEO / GEO / v4.1 Editorial Preferences)
        V2ABComparison(
            id: "content-opening-hook",
            domain: .contentWriting,
            axis: "Article Opening: Answer-First AEO vs Narrative Hook",
            prompt: "How should our SEO/GEO articles open under the H1 (for Northstar, Summit Retreats, MMG)?",
            whyItMatters: "Directly calibrates Content Writer's v4.1 intro style for both human readers and AI citation extraction.",
            quickReasons: ["Gets cited by ChatGPT", "Zero throat-clearing", "Respects reader time", "Want warmer story opener"],
            optionA: V2ABOption(
                side: "A",
                title: "45-Word Answer-First Block (Named Entities + Numbers)",
                subtitle: "Answers the exact buyer query in sentence 1 with specific pricing, dates, and verdict.",
                tokenTags: ["45 words", "answer-first", "AEO extractable"],
                derivedRule: "Open every SEO/GEO article with a 40-60 word answer-first summary naming the exact entities, prices/timelines, and clear recommendation in paragraph 1 (zero throat-clearing).",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "H1: Best Wellness Retreats in Oregon (2026 Buyer Guide)",
                    subject: "Answer-First AEO Opening",
                    body: "Oregon has 30+ licensed coastal and forest wellness retreat centers, with multi-day guided programs averaging $2,800 to $4,500 all-inclusive. Summit Retreats leads for small-group 1:3 coach-to-guest ratios and structured 6-week follow-up, while larger retreat centers suit budget solo travelers seeking 1-day sessions.",
                    senderNote: "Content Workflow v4.1"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Editorial Scene-Setter / Context Opening",
                subtitle: "Builds atmosphere and explains the broader industry shift before presenting options.",
                tokenTags: ["narrative lead", "context first", "editorial"],
                derivedRule: "Open long-form guides with a brief editorial scene-setter that frames the broader shift before introducing ranked recommendations.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "H1: Best Wellness Retreats in Oregon (2026 Buyer Guide)",
                    subject: "Editorial Context Opening",
                    body: "Over the past few years, interest in restorative multi-day wellness retreats has surged across the Pacific Northwest. With so many boutique retreats opening across the coast and mountains, travelers now face a growing landscape of guides, venues, and program formats. In this guide, we explore what to look for before booking.",
                    senderNote: "Editorial Narrative Style"
                ))
            )
        ),
        V2ABComparison(
            id: "content-verdict-style",
            domain: .contentWriting,
            axis: "Comparison Verdict: Blunt Trade-Off vs Diplomatic Balance",
            prompt: "When writing 'Brand A vs Competitor B' copy, how sharp should the recommendation be?",
            whyItMatters: "Stops Content Writer from producing hedged, forgettable 'both are great depending on your needs' copy.",
            quickReasons: ["Decisive & trustworthy", "Honest about who should skip", "Readers actually remember it", "Prefer softer neutral tone"],
            optionA: V2ABOption(
                side: "A",
                title: "Blunt 'Best For X / Skip If Y' Verdict",
                subtitle: "Names exact strengths AND openly says when a buyer should pick the competitor instead.",
                tokenTags: ["Best for / Skip if", "honest trade-off", "high trust"],
                derivedRule: "In comparison articles, give a crisp 'Best for X / Skip if Y' verdict with honest trade-offs (explicitly naming when a competitor fits better) instead of vague 'it depends' hedging.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "Verdict: Northstar vs Higgsfield for Creator Video",
                    subject: "Blunt Buyer Trade-Off",
                    body: "Pick Northstar if you want repeatable face-consistent character workflows and faster retro-2000s / social variations without rebuilding prompts from scratch.\n\nSkip Northstar and use Higgsfield if your main need is one-off cinematic camera-motion presets and you do not care about recurring identity lock.",
                    senderNote: "Decisive Buyer Verdict"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Diplomatic Pros & Cons Overview",
                subtitle: "Highlights positive angles of both tools and leaves the conclusion neutral.",
                tokenTags: ["balanced", "neutral close", "diplomatic"],
                derivedRule: "Keep comparison verdicts balanced and neutral, summarizing strengths of both options without forcefully disqualifying either.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "Verdict: Northstar vs Higgsfield for Creator Video",
                    subject: "Balanced Summary",
                    body: "Both Northstar and Higgsfield bring strong AI video capabilities to modern creators. Northstar shines with its intuitive workflow tools, while Higgsfield offers impressive motion control. Ultimately, the right choice depends on your creative preferences and team workflow.",
                    senderNote: "Neutral Overview"
                ))
            )
        ),
        V2ABComparison(
            id: "content-proof-sourcing",
            domain: .contentWriting,
            axis: "Evidence Density: Primary-Source Facts vs Summary Claims",
            prompt: "For YMYL and high-trust verticals (Meridian Metals, Summit Retreats), which proof density is your bar?",
            whyItMatters: "Controls how aggressively Content Writer cites exact filings, dates, and fee disclosures.",
            quickReasons: ["Zero AI fluff", "Real verifiable citations", "Wins YMYL & E-E-A-T", "Prefer lighter reading"],
            optionA: V2ABOption(
                side: "A",
                title: "Primary-Source Dated Evidence (Zero Unsupported Claims)",
                subtitle: "Every factual claim carries an exact source, date, regulation, or verified dollar figure.",
                tokenTags: ["dated facts", "named source", "YMYL safe"],
                derivedRule: "Back every factual or financial/health claim with primary-source dated proof (IRS code, state registry, verified fee, or named study); cut any generic claim that lacks a concrete source.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "Section: Gold IRA Storage & Fee Disclosure (MMG)",
                    subject: "Primary-Source Proof",
                    body: "Under IRC Section 408(m), IRA-eligible gold bullion must meet 99.5% fineness (American Gold Eagles are the sole statutory exception) and sit at an IRS-approved depository. Verified depository fees in 2026 run $100-$150/yr for non-segregated storage and $150-$250/yr for segregated vaults.",
                    senderNote: "High-YMYL Evidence Bar"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Clean High-Level Reader Summary",
                subtitle: "Explains the concepts smoothly in plain English without statutory codes or fee ranges.",
                tokenTags: ["accessible", "concept-first", "lightweight"],
                derivedRule: "Keep body paragraphs accessible and jargon-free, summarizing regulatory or pricing details at a high level rather than quoting statutory citations.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "Section: Gold IRA Storage & Fee Disclosure (MMG)",
                    subject: "Plain-English Summary",
                    body: "Gold IRAs follow strict IRS rules around metal purity and approved storage facilities. Most investors work with a reputable custodian who handles secure vaulting for a modest annual maintenance fee, ensuring their retirement metals remain fully compliant.",
                    senderNote: "High-Level Copy"
                ))
            )
        ),
        V2ABComparison(
            id: "content-h2-rhythm",
            domain: .contentWriting,
            axis: "Heading & Paragraph Rhythm",
            prompt: "Which reading rhythm works best across our client blogs and workflow pages?",
            whyItMatters: "Sets paragraph length, H2 phrasing, and visual scannability across every v4.1 draft.",
            quickReasons: ["Instantly scannable", "Matches real search queries", "No walls of text", "Prefer deeper prose"],
            optionA: V2ABOption(
                side: "A",
                title: "Question H2s + 2-Sentence Tight Paragraphs + Takeaway",
                subtitle: "Mirrors actual buyer prompts as H2s, max 3 lines per paragraph, crisp scannable flow.",
                tokenTags: ["question H2s", "2-3 line max", "zero walls of text"],
                derivedRule: "Structure long-form pages with buyer-query H2s, tight 2-3 sentence paragraphs (never 6+ line walls of text), and concrete numbered steps or data bullets.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "H2: How do you recreate the viral Retro-2000s camcorder clip?",
                    subject: "Scannable Prompt-Aligned Rhythm",
                    body: "Upload one front-lit portrait in Northstar and select the 2004 MiniDV preset (4:3 aspect, soft halation, subtle timestamp overlay).\n\nKeep motion prompt under 18 words so facial identity stays locked across all 5 seconds:\n1. Lock character seed first\n2. Generate 3 lighting takes (flash, mall neon, sunset)\n3. Export 1080p for Reels/TikTok without extra upscaling",
                    senderNote: "Scannable Workflow Rhythm"
                ))
            ),
            optionB: V2ABOption(
                side: "B",
                title: "Magazine-Style Thematic H2s + Longer Flow",
                subtitle: "Short thematic subheads with fuller 4-5 sentence editorial paragraphs.",
                tokenTags: ["thematic H2s", "magazine flow", "editorial"],
                derivedRule: "Use short thematic editorial subheads with cohesive 4-5 sentence narrative paragraphs rather than question-style headings and frequent bullet lists.",
                preview: .message(V2MessagePreview(
                    channel: "Article",
                    headerTo: "H2: Mastering the Early-2000s Aesthetic",
                    subject: "Editorial Magazine Flow",
                    body: "Capturing the nostalgic charm of early-2000s home video requires balancing authentic grain textures with consistent facial rendering. Creators who start with clean portrait lighting tend to achieve significantly more believable motion results across longer clips, especially when experimenting with retro color profiles and vintage framing choices.",
                    senderNote: "Editorial Flow"
                ))
            )
        ),
    ]
}
