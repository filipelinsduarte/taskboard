#if os(macOS)
import AppKit
import Observation
import Shared
import SwiftUI

enum V2WorkspaceSection: String, CaseIterable, Hashable {
    case projects
    case tasks
    case agents
    case learning

    var label: String {
        switch self {
        case .projects: return "Projects"
        case .tasks: return "All tasks"
        case .agents: return "All agents"
        case .learning: return "Learning"
        }
    }

    var systemImage: String {
        switch self {
        case .projects: return "target"
        case .tasks: return "square.grid.2x2"
        case .agents: return "cpu"
        case .learning: return "brain.head.profile"
        }
    }
}

enum V2AgentsPresentation: String, CaseIterable {
    case cards
    case list

    var label: String {
        switch self {
        case .cards: return "Cards"
        case .list: return "List"
        }
    }

    var systemImage: String {
        switch self {
        case .cards: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum V2AgentRoleCategory: String, CaseIterable, Hashable, Sendable {
    case coordinatorOps
    case seoSearch
    case contentEditorial
    case researchAnalytics
    case growthSalesPR
    case productEngineering
    case videoCreative

    var label: String {
        switch self {
        case .coordinatorOps: return "Coordinator & Ops"
        case .seoSearch: return "SEO & Search"
        case .contentEditorial: return "Content & Editorial"
        case .researchAnalytics: return "Research & Analytics"
        case .growthSalesPR: return "Growth, Sales & PR"
        case .productEngineering: return "Product & Engineering"
        case .videoCreative: return "Video & Creative"
        }
    }

    var systemImage: String {
        switch self {
        case .coordinatorOps: return "person.crop.circle.badge.checkmark"
        case .seoSearch: return "magnifyimmglass"
        case .contentEditorial: return "doc.text"
        case .researchAnalytics: return "chart.bar.xaxis"
        case .growthSalesPR: return "megaphone"
        case .productEngineering: return "wrench.and.screwdriver"
        case .videoCreative: return "film"
        }
    }

    var tintColor: Color {
        switch self {
        case .coordinatorOps: return V2Theme.focusBlue
        case .seoSearch: return Color(hex: 0x0D9488)
        case .contentEditorial: return Color(hex: 0x7C3AED)
        case .researchAnalytics: return Color(hex: 0x2563EB)
        case .growthSalesPR: return V2Theme.revisionOrange
        case .productEngineering: return V2Theme.doneGreen
        case .videoCreative: return Color(hex: 0xDB2777)
        }
    }
}

enum V2AgentPurposeCategory: String, CaseIterable, Hashable, Sendable {
    case taskInboxOps
    case clientSupport
    case outreachSalesBacklinks
    case technicalSEOAnalytics
    case topicEngineContent
    case redditSocialBrand
    case marketProductResearch
    case webEngineeringVentures
    case videoCreative

    var label: String {
        switch self {
        case .taskInboxOps: return "Task & Inbox Ops"
        case .clientSupport: return "Client & Support"
        case .outreachSalesBacklinks: return "Outreach, Sales & Backlinks"
        case .technicalSEOAnalytics: return "Technical SEO & Analytics"
        case .topicEngineContent: return "Topic Engine & Content"
        case .redditSocialBrand: return "Reddit, Social & Brand"
        case .marketProductResearch: return "Market & Product Research"
        case .webEngineeringVentures: return "Web, Engineering & Ventures"
        case .videoCreative: return "Video & Creative"
        }
    }
}

struct V2AgentFacets: Equatable {
    var platform: String? = nil
    var roles: Set<V2AgentRoleCategory> = []
    var purposes: Set<V2AgentPurposeCategory> = []

    var isEmpty: Bool {
        platform == nil && roles.isEmpty && purposes.isEmpty
    }

    var activeFilterCount: Int {
        (platform != nil ? 1 : 0) + roles.count + purposes.count
    }

    var dropdownFilterCount: Int {
        roles.count + purposes.count
    }
}

struct V2AgentEntry: Identifiable, Equatable, Sendable {
    let definition: AgentDefinition
    let id: String
    let displayName: String
    let roleCategory: V2AgentRoleCategory
    let purposes: [V2AgentPurposeCategory]
    let shortSummary: String
    let fullSummary: String
    let boundary: String?
    let searchableText: String
    let sourceIcon: SourceIcon

    var platform: String { definition.platform }
    var model: String? { definition.model }
    var rawName: String { definition.name }
    var hasSeparateRawSlug: Bool {
        displayName.caseInsensitiveCompare(definition.name) != .orderedSame
    }
}

@MainActor
@Observable
final class V2AgentsModel {
    private(set) var entries: [V2AgentEntry] = []
    private(set) var loaded = false

    private var loading = false

    func loadIfNeeded() {
        guard !loaded, !loading else { return }
        reload()
    }

    func reload() {
        guard !loading else { return }
        loading = true
        Task {
            let classified = await Task.detached(priority: .userInitiated) {
                AgentDirectory.load()
                    .map(Self.classify)
                    .sorted { lhs, rhs in
                        lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
                    }
            }.value
            entries = classified
            loaded = true
            loading = false
        }
    }

    func matchingDropdownFilters(facets: V2AgentFacets, query: String) -> [V2AgentEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = trimmed.isEmpty ? "" : V2PriorityEngine.foldForSearch(trimmed)
        let hasRoles = !facets.roles.isEmpty
        let hasPurposes = !facets.purposes.isEmpty

        if !hasRoles && !hasPurposes && folded.isEmpty {
            return entries
        }

        return entries.filter { entry in
            if hasRoles, !facets.roles.contains(entry.roleCategory) { return false }
            if hasPurposes, !entry.purposes.contains(where: { facets.purposes.contains($0) }) { return false }
            if !folded.isEmpty, !entry.searchableText.contains(folded) { return false }
            return true
        }
    }

    func filteredEntries(facets: V2AgentFacets, query: String) -> [V2AgentEntry] {
        let base = matchingDropdownFilters(facets: facets, query: query)
        guard let platform = facets.platform else { return base }
        return base.filter { $0.platform.caseInsensitiveCompare(platform) == .orderedSame }
    }

    func platformCounts(facets: V2AgentFacets, query: String) -> [(platform: String, count: Int)] {
        let base = matchingDropdownFilters(facets: facets, query: query)
        var counts: [String: Int] = [:]
        for entry in base {
            counts[entry.platform, default: 0] += 1
        }
        var allPlatforms = Set(entries.map(\.platform))
        if let active = facets.platform { allPlatforms.insert(active) }
        let preferredOrder = ["TaskBoard Brain", "Claude", "Codex"]
        let sortedPlatforms = allPlatforms.sorted { a, b in
            let ia = preferredOrder.firstIndex(of: a) ?? Int.max
            let ib = preferredOrder.firstIndex(of: b) ?? Int.max
            if ia != ib { return ia < ib }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return sortedPlatforms.map { ($0, counts[$0] ?? 0) }
    }

    var availableRoles: [V2AgentRoleCategory] {
        let present = Set(entries.map(\.roleCategory))
        let ordered = V2AgentRoleCategory.allCases.filter { present.contains($0) }
        return ordered.isEmpty ? V2AgentRoleCategory.allCases : ordered
    }

    var availablePurposes: [V2AgentPurposeCategory] {
        let present = Set(entries.flatMap(\.purposes))
        let ordered = V2AgentPurposeCategory.allCases.filter { present.contains($0) }
        return ordered.isEmpty ? V2AgentPurposeCategory.allCases : ordered
    }

    // MARK: - Pure Classification

    nonisolated static func classify(_ definition: AgentDefinition) -> V2AgentEntry {
        let displayName = formattedDisplayName(definition.name, platform: definition.platform)
        let (cleanRole, roleBoundary) = splitBoundary(definition.role)

        let rawSummary: String = {
            let trimmedSummary = definition.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSummary.hasPrefix(definition.role + "\n\n") {
                return String(trimmedSummary.dropFirst(definition.role.count + 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if trimmedSummary == definition.role {
                return ""
            }
            return trimmedSummary
        }()

        let (cleanSummaryBody, summaryBoundary) = splitBoundary(rawSummary)
        let boundary = roleBoundary ?? summaryBoundary

        let shortSummary: String = {
            if !cleanRole.isEmpty && cleanRole.lowercased() != "custom \(definition.platform.lowercased()) agent" {
                return cleanRole
            }
            if !cleanSummaryBody.isEmpty {
                return cleanSummaryBody
            }
            return definition.role.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        let fullSummary: String = {
            var parts: [String] = []
            if !cleanRole.isEmpty { parts.append(cleanRole) }
            if !cleanSummaryBody.isEmpty && !cleanSummaryBody.localizedStandardContains(cleanRole) {
                parts.append(cleanSummaryBody)
            } else if parts.isEmpty && !cleanSummaryBody.isEmpty {
                parts.append(cleanSummaryBody)
            }
            return parts.joined(separator: "\n\n")
        }()

        let slug = definition.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let corpus = [
            definition.name,
            definition.role,
            definition.summary,
            definition.responsibilities.joined(separator: " "),
            definition.skills.joined(separator: " "),
            definition.connectors.joined(separator: " ")
        ].joined(separator: " ").lowercased()

        let roleCategory = classifyRole(slug: slug, corpus: corpus)
        let purposes = classifyPurposes(slug: slug, corpus: corpus, role: roleCategory)

        let searchableRaw = [
            displayName,
            definition.name,
            definition.platform,
            definition.model ?? "",
            roleCategory.label,
            purposes.map(\.label).joined(separator: " "),
            definition.role,
            definition.summary,
            definition.responsibilities.joined(separator: " "),
            definition.routines.map { "\($0.name) \($0.schedule)" }.joined(separator: " "),
            definition.skills.joined(separator: " "),
            definition.connectors.joined(separator: " "),
            definition.memory.joined(separator: " "),
            definition.recentWork.joined(separator: " ")
        ].joined(separator: " ")

        return V2AgentEntry(
            definition: definition,
            id: definition.id,
            displayName: displayName,
            roleCategory: roleCategory,
            purposes: purposes,
            shortSummary: shortSummary,
            fullSummary: fullSummary,
            boundary: boundary,
            searchableText: V2PriorityEngine.foldForSearch(searchableRaw),
            sourceIcon: SourceIcon(source: definition.platform)
        )
    }

    nonisolated static func formattedDisplayName(_ raw: String, platform: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        // Preserve authored human names from TaskBoard Brain (spaces, capitalization, symbols).
        if trimmed.contains(" ") || trimmed.contains("&") || trimmed.contains("+") {
            return trimmed
        }
        // Convert slugged Claude / Codex agent names into crisp display titles.
        let special: [String: String] = [
            "d-afonso-henriques": "D. Afonso Henriques",
            "eze-credit-services": "EZE Credit Services",
            "ga4-analyst": "GA4 Analyst",
            "ga4-collector": "GA4 Collector",
            "gsc-analyst": "GSC Analyst",
            "gtm-advisor": "GTM Advisor",
            "linkedin-agent": "LinkedIn Agent",
            "acme-api-agent": "Acme Analytics API Agent",
            "serp-analysis-agent": "SERP Analysis Agent",
            "source-one": "Source.One",
            "vasco-da-gama": "Vasco da Gama"
        ]
        if let mapped = special[trimmed.lowercased()] {
            return mapped
        }
        let acronyms: Set<String> = ["ai", "api", "cms", "crm", "dns", "ga4", "gsc", "gtm", "pr", "qa", "seo", "serp", "ux"]
        return trimmed
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { token -> String in
                let lower = token.lowercased()
                if acronyms.contains(lower) { return lower.uppercased() }
                return lower.prefix(1).uppercased() + lower.dropFirst()
            }
            .joined(separator: " ")
    }

    nonisolated private static func splitBoundary(_ text: String) -> (body: String, boundary: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }
        guard let range = trimmed.range(of: "Boundary:", options: [.caseInsensitive]) else {
            return (trimmed, nil)
        }
        let before = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let after = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (before, after.isEmpty ? nil : after)
    }

    nonisolated private static func classifyRole(slug: String, corpus: String) -> V2AgentRoleCategory {
        // Explicit name/slug overrides first so every known roster agent maps unambiguously.
        let explicit: [String: V2AgentRoleCategory] = [
            "chief": .coordinatorOps,
            "tasks & follow-ups": .coordinatorOps,
            "daily summaries": .coordinatorOps,
            "documenter": .coordinatorOps,
            "argus": .coordinatorOps,
            "acme-api-agent": .coordinatorOps,
            "lexguide + growthco": .coordinatorOps,
            "d-afonso-henriques": .coordinatorOps,

            "seo agent": .seoSearch,
            "expired domains agent": .seoSearch,
            "zeus": .seoSearch,
            "gsc-analyst": .seoSearch,
            "serp-analysis-agent": .seoSearch,
            "search-demand-research": .seoSearch,
            "eze-credit-services": .seoSearch,
            "source-one": .seoSearch,
            "topic-seed-builder": .seoSearch,
            "topic-candidate-curator": .seoSearch,
            "topic-clustering": .seoSearch,
            "topic-scout": .seoSearch,
            "topic-universe": .seoSearch,
            "opportunity-scoring": .seoSearch,

            "content writer": .contentEditorial,
            "online writer (reddit, linkedin, medium, substack, etc.)": .contentEditorial,
            "social media planner": .contentEditorial,
            "blog-agent": .contentEditorial,
            "linkedin-agent": .contentEditorial,
            "brief-builder": .contentEditorial,
            "content-strategy": .contentEditorial,
            "editorial-review": .contentEditorial,
            "publishing-operator": .contentEditorial,

            "user tester & research": .researchAnalytics,
            "sales-agent": .researchAnalytics,
            "ga4-analyst": .researchAnalytics,
            "ga4-collector": .researchAnalytics,
            "brand-profiler": .researchAnalytics,
            "brand-market-synthesis": .researchAnalytics,
            "feature-research-agent": .researchAnalytics,
            "pricing-research-agent": .researchAnalytics,
            "evidence-normalizer": .researchAnalytics,
            "reddit-research": .researchAnalytics,
            "social-listening": .researchAnalytics,
            "voice-of-customer": .researchAnalytics,
            "audience-language-analyst": .researchAnalytics,

            "sales rep": .growthSalesPR,
            "partnerships agent": .growthSalesPR,
            "placement agent": .growthSalesPR,
            "ads expert": .growthSalesPR,
            "support agent": .growthSalesPR,
            "apollo": .growthSalesPR,
            "gtm-advisor": .growthSalesPR,
            "vasco-da-gama": .growthSalesPR,

            "devops": .productEngineering,
            "einstein": .productEngineering,
            "steve-jobs": .productEngineering,

            "video producer & editor": .videoCreative,
            "ridley-scott": .videoCreative
        ]
        if let mapped = explicit[slug] {
            return mapped
        }

        // Heuristic fallback for any new agents added later.
        if corpus.contains("video") || corpus.contains("film") || corpus.contains("storyboard") {
            return .videoCreative
        }
        if corpus.contains("dns") || corpus.contains("cloudflare") || corpus.contains("hosting") || corpus.contains("engineer") || corpus.contains("codebase") {
            return .productEngineering
        }
        if corpus.contains("backlink") || corpus.contains("sales") || corpus.contains("outbound") || corpus.contains("partnership") || corpus.contains("paid media") || corpus.contains("support") {
            return .growthSalesPR
        }
        if corpus.contains("seo") || corpus.contains("serp") || corpus.contains("search console") || corpus.contains("keyword") || corpus.contains("topic cluster") {
            return .seoSearch
        }
        if corpus.contains("writer") || corpus.contains("editorial") || corpus.contains("blog") || corpus.contains("cms") || corpus.contains("brief") || corpus.contains("linkedin") || corpus.contains("social media") {
            return .contentEditorial
        }
        if corpus.contains("ga4") || corpus.contains("analytics") || corpus.contains("research") || corpus.contains("voice of customer") || corpus.contains("transcript") {
            return .researchAnalytics
        }
        return .coordinatorOps
    }

    nonisolated private static func classifyPurposes(
        slug: String,
        corpus: String,
        role: V2AgentRoleCategory
    ) -> [V2AgentPurposeCategory] {
        var result: [V2AgentPurposeCategory] = []
        func add(_ purpose: V2AgentPurposeCategory) {
            if !result.contains(purpose) { result.append(purpose) }
        }

        // Task & Inbox Ops
        if ["chief", "tasks & follow-ups", "daily summaries", "documenter", "argus", "acme-api-agent"].contains(slug)
            || corpus.contains("inbox triage") || corpus.contains("briefings") || corpus.contains("playbooks") || corpus.contains("monitors and reports") {
            add(.taskInboxOps)
        }

        // Client & Support
        if ["support agent", "user tester & research", "eze-credit-services", "source-one", "seo agent"].contains(slug)
            || corpus.contains("trial and prospect support") || corpus.contains("client account") {
            add(.clientSupport)
        }

        // Outreach, Sales & Backlinks
        if ["sales rep", "apollo", "gtm-advisor", "partnerships agent", "placement agent", "vasco-da-gama", "expired domains agent"].contains(slug)
            || corpus.contains("backlink") || corpus.contains("outbound sales") || corpus.contains("deal velocity") || corpus.contains("expired domains") {
            add(.outreachSalesBacklinks)
        }

        // Technical SEO & Analytics
        if ["seo agent", "zeus", "ga4-analyst", "ga4-collector", "gsc-analyst", "serp-analysis-agent", "search-demand-research", "sales-agent", "eze-credit-services", "source-one"].contains(slug)
            || corpus.contains("search console") || corpus.contains("ga4") || corpus.contains("live serps") || corpus.contains("technical and content seo") {
            add(.technicalSEOAnalytics)
        }

        // Topic Engine & Content
        if [
            "content writer", "blog-agent", "brief-builder", "content-strategy", "editorial-review",
            "publishing-operator", "topic-seed-builder", "topic-candidate-curator", "topic-clustering",
            "topic-scout", "topic-universe", "opportunity-scoring", "evidence-normalizer"
        ].contains(slug) || corpus.contains("topic engine") || corpus.contains("sanity cms") {
            add(.topicEngineContent)
        }

        // Reddit, Social & Brand
        if [
            "online writer (reddit, linkedin, medium, substack, etc.)", "social media planner",
            "linkedin-agent", "ads expert", "reddit-research", "social-listening",
            "voice-of-customer", "audience-language-analyst", "sales-agent"
        ].contains(slug) || corpus.contains("reddit") || corpus.contains("linkedin") || corpus.contains("social posts") {
            add(.redditSocialBrand)
        }

        // Market & Product Research
        if [
            "brand-profiler", "brand-market-synthesis", "feature-research-agent",
            "pricing-research-agent", "user tester & research", "steve-jobs", "gtm-advisor"
        ].contains(slug) || corpus.contains("pricing research") || corpus.contains("product capabilities") || corpus.contains("brand overviews") {
            add(.marketProductResearch)
        }

        // Web, Engineering & Ventures
        if ["devops", "einstein", "lexguide + growthco", "d-afonso-henriques"].contains(slug)
            || corpus.contains("cloudflare") || corpus.contains("example.com") || corpus.contains("side ventures") {
            add(.webEngineeringVentures)
        }

        // Video & Creative
        if ["video producer & editor", "ridley-scott"].contains(slug) || corpus.contains("video") {
            add(.videoCreative)
        }

        // Guarantee at least one purpose from the role category.
        if result.isEmpty {
            switch role {
            case .coordinatorOps: add(.taskInboxOps)
            case .seoSearch: add(.technicalSEOAnalytics)
            case .contentEditorial: add(.topicEngineContent)
            case .researchAnalytics: add(.marketProductResearch)
            case .growthSalesPR: add(.outreachSalesBacklinks)
            case .productEngineering: add(.webEngineeringVentures)
            case .videoCreative: add(.videoCreative)
            }
        }
        return result
    }
}

// MARK: - Agents Card Grid View

struct V2AgentsCardsGrid: View {
    let entries: [V2AgentEntry]
    let selectedAgentID: String?
    let onSelect: (V2AgentEntry) -> Void
    let onOpenDetail: (V2AgentEntry) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 276, maximum: 360), spacing: 14, alignment: .top)
    ]

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(entries) { entry in
                    V2AgentCard(
                        entry: entry,
                        isSelected: selectedAgentID == entry.id,
                        onSelect: { onSelect(entry) },
                        onOpenDetail: { onOpenDetail(entry) }
                    )
                }
            }
            .padding(22)
        }
    }
}

private struct V2AgentCard: View {
    let entry: V2AgentEntry
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenDetail: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = V2Theme.cardShape

        VStack(alignment: .leading, spacing: 10) {
                // Platform + Role row
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        V2SourceIconView(entry.sourceIcon, size: 13)
                        Text(entry.platform)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.clear, in: Capsule())
                    .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))

                    Spacer(minLength: 4)

                    V2StyledChip(
                        text: entry.roleCategory.label,
                        tint: entry.roleCategory.tintColor,
                        style: .outline
                    )
                }

                // Agent avatar + title
                HStack(alignment: .center, spacing: 10) {
                    V2AgentAvatarView(
                        agentName: entry.rawName.isEmpty ? entry.displayName : entry.rawName,
                        size: 36
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.displayName)
                            .font(V2Theme.cardTitle)
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if entry.hasSeparateRawSlug {
                            Text(entry.rawName)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                // Summary
                if !entry.shortSummary.isEmpty {
                    Text(entry.shortSummary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textSecondary)
                        .lineSpacing(2.5)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)

                // Purpose chips + metadata footer
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        ForEach(entry.purposes.prefix(2), id: \.self) { purpose in
                            Text(purpose.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(V2Theme.textSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                        }
                        if entry.purposes.count > 2 {
                            Text("+\(entry.purposes.count - 2)")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                    }

                    HStack(spacing: 10) {
                        if !entry.definition.routines.isEmpty {
                            metaBadge(
                                icon: "clock",
                                text: "\(entry.definition.routines.count) routine\(entry.definition.routines.count == 1 ? "" : "s")"
                            )
                        }
                        if !entry.definition.connectors.isEmpty {
                            metaBadge(
                                icon: "link",
                                text: "\(entry.definition.connectors.count) connector\(entry.definition.connectors.count == 1 ? "" : "s")"
                            )
                        } else if !entry.definition.skills.isEmpty {
                            metaBadge(
                                icon: "wrench",
                                text: "\(entry.definition.skills.count) tool\(entry.definition.skills.count == 1 ? "" : "s")"
                            )
                        }
                        if let model = entry.model, !model.isEmpty {
                            Spacer(minLength: 0)
                            Text(model)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
            .background(V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isSelected ? V2Theme.focusBlue : (hovered ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .shadow(
                color: hovered ? V2Theme.cardHoverShadow : V2Theme.cardShadow,
                radius: hovered ? 10 : 4,
                y: hovered ? 4 : 1.5
            )
            .contentShape(shape)
            .onHover { inside in
                withAnimation(V2Theme.snappy) { hovered = inside }
            }
            .onTapGesture(count: 2) {
                onSelect()
                onOpenDetail()
            }
            .onTapGesture(count: 1) {
                onSelect()
            }
            .contextMenu {
                Button("Open full profile") {
                    onSelect()
                    onOpenDetail()
                }
                if let url = entry.definition.openURL {
                    Button(url.isFileURL ? "Open definition file" : "Open agent chat") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
    }

    private func metaBadge(icon: String, text: String) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
            Text(text)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(V2Theme.textTertiary)
        .lineLimit(1)
    }
}

// MARK: - Agents List View

struct V2AgentsListView: View {
    let entries: [V2AgentEntry]
    let selectedAgentID: String?
    let onSelect: (V2AgentEntry) -> Void
    let onOpenDetail: (V2AgentEntry) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 6) {
                ForEach(entries) { entry in
                    V2AgentListRow(
                        entry: entry,
                        isSelected: selectedAgentID == entry.id,
                        onSelect: { onSelect(entry) },
                        onOpenDetail: { onOpenDetail(entry) }
                    )
                }
            }
            .padding(22)
        }
    }
}

private struct V2AgentListRow: View {
    let entry: V2AgentEntry
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenDetail: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        HStack(spacing: 12) {
                V2AgentAvatarView(
                    agentName: entry.rawName.isEmpty ? entry.displayName : entry.rawName,
                    size: 30
                )

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 7) {
                        Text(entry.displayName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineLimit(1)

                        Text(entry.platform)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(V2Theme.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))

                        if let model = entry.model, !model.isEmpty {
                            Text(model)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    if !entry.shortSummary.isEmpty {
                        Text(entry.shortSummary)
                            .font(.system(size: 12))
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    V2StyledChip(
                        text: entry.roleCategory.label,
                        tint: entry.roleCategory.tintColor,
                        style: .outline
                    )

                    if let firstPurpose = entry.purposes.first {
                        V2Chip(
                            text: firstPurpose.label,
                            color: V2Theme.textSecondary,
                            background: V2Theme.chipFill,
                            border: V2Theme.border
                        )
                    }

                    if !entry.definition.routines.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 10, weight: .semibold))
                            Text("\(entry.definition.routines.count)")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 6)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hovered || isSelected ? V2Theme.textSecondary : V2Theme.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isSelected ? V2Theme.surfaceRaised : V2Theme.surface, in: shape)
            .overlay(
                shape.strokeBorder(
                    isSelected ? V2Theme.focusBlue : (hovered ? V2Theme.borderStrong : V2Theme.border),
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .shadow(
                color: hovered ? V2Theme.listRowHoverShadow : .clear,
                radius: hovered ? 6 : 0,
                y: hovered ? 2 : 0
            )
            .contentShape(shape)
            .onHover { inside in
                withAnimation(V2Theme.snappy) { hovered = inside }
            }
            .onTapGesture(count: 2) {
                onSelect()
                onOpenDetail()
            }
            .onTapGesture(count: 1) {
                onSelect()
            }
            .contextMenu {
                Button("Open full profile") {
                    onSelect()
                    onOpenDetail()
                }
                if let url = entry.definition.openURL {
                    Button(url.isFileURL ? "Open definition file" : "Open agent chat") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
    }
}

// MARK: - Right-Side Agent Detail Inspector Pane

struct V2AgentDetailPane: View {
    let entry: V2AgentEntry
    let onOpenFullDetail: () -> Void
    var onEditWithChat: (() -> Void)? = nil
    let onClose: () -> Void

    @State private var selectedTab: V2AgentPaneTab = .overview

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 8) {
                V2AgentAvatarView(
                    agentName: entry.rawName.isEmpty ? entry.displayName : entry.rawName,
                    size: 24
                )
                Text(entry.platform)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V2Theme.textSecondary)

                if let model = entry.model, !model.isEmpty {
                    Text(model)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(V2Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(V2Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                }

                Spacer()

                if let onEditWithChat {
                    V2SecondaryButton(
                        title: "Edit with Chat",
                        systemImage: "bubble.left.and.text.bubble.right",
                        compact: true
                    ) {
                        onEditWithChat()
                    }
                    .help("Edit this agent's role, responsibilities, memory, or tools via chat")
                } else if let openURL = entry.definition.openURL {
                    V2GhostButton(
                        title: openURL.isFileURL ? "Open file" : "Open chat",
                        systemImage: openURL.isFileURL ? "doc.text" : "arrow.up.right.square",
                        compact: true
                    ) {
                        NSWorkspace.shared.open(openURL)
                    }
                }

                V2TopBarIconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    size: 28,
                    iconSize: 12,
                    helpText: "Open centered profile"
                ) {
                    onOpenFullDetail()
                }

                V2TopBarIconButton(
                    systemImage: "xmark",
                    size: 28,
                    iconSize: 12,
                    helpText: "Close agent details"
                ) {
                    onClose()
                }
            }
            .padding(.top, 18)
            .padding(.bottom, 8)
            .padding(.horizontal, 16)
            .frame(height: V2Theme.topBarHeight)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                let overviewCount = entry.definition.responsibilities.count
                let memoryCount = entry.definition.memory.count + entry.definition.recentWork.count

                VStack(alignment: .leading, spacing: 16) {
                    // Agent title + Role + Purposes (outline labels only)
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.displayName)
                                .font(.system(size: 18, weight: .semibold))
                                .tracking(-0.2)
                                .foregroundStyle(V2Theme.textPrimary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)

                            if entry.hasSeparateRawSlug {
                                Text(entry.rawName)
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .textSelection(.enabled)
                            }
                        }

                        V2FlowLayout(spacing: 5, lineSpacing: 5) {
                            V2StyledChip(
                                text: entry.roleCategory.label,
                                tint: entry.roleCategory.tintColor,
                                style: .outline
                            )
                            ForEach(entry.purposes, id: \.self) { purpose in
                                V2StyledChip(
                                    text: purpose.label,
                                    tint: V2Theme.textSecondary,
                                    style: .outline,
                                    muted: true
                                )
                            }
                        }
                    }

                    // Midnight Underline Tab Bar (Overview | Memory & tools)
                    V2UnderlineTabBar(
                        items: [
                            .init(tab: .overview, title: V2AgentPaneTab.overview.label, count: overviewCount > 0 ? overviewCount : nil),
                            .init(tab: .memory, title: V2AgentPaneTab.memory.label, count: memoryCount > 0 ? memoryCount : nil)
                        ],
                        selection: $selectedTab
                    )

                    switch selectedTab {
                    case .overview:
                        if !entry.fullSummary.isEmpty {
                            detailSection(title: "WHAT IT DOES") {
                                Text(entry.fullSummary)
                                    .font(V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(3.5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if let boundary = entry.boundary, !boundary.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 5) {
                                    Image(systemName: "shield.lefthalf.filled")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(V2Theme.revisionOrange)
                                    Text("BOUNDARY")
                                        .font(.system(size: 10, weight: .semibold))
                                        .tracking(0.5)
                                        .foregroundStyle(V2Theme.revisionOrange)
                                }
                                Text(boundary)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(2.5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                            )
                        }

                        if !entry.definition.responsibilities.isEmpty {
                            detailSection(title: "RESPONSIBILITIES") {
                                bulletList(entry.definition.responsibilities)
                            }
                        }

                        if !entry.definition.routines.isEmpty {
                            detailSection(title: "SCHEDULED ROUTINES") {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(entry.definition.routines.enumerated()), id: \.offset) { _, routine in
                                        VStack(alignment: .leading, spacing: 2.5) {
                                            Text(routine.name)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .textSelection(.enabled)
                                            Text(routine.schedule)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(V2Theme.textSecondary)
                                                .textSelection(.enabled)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(V2Theme.border, lineWidth: 1)
                                        )
                                    }
                                }
                            }
                        }

                        if !entry.definition.skills.isEmpty {
                            detailSection(title: entry.platform == "Claude" ? "TOOLS" : "SKILLS") {
                                chipCloud(entry.definition.skills, icon: "wrench")
                            }
                        }

                    case .memory:
                        if !entry.definition.memory.isEmpty {
                            detailSection(title: "MEMORY & RULES") {
                                bulletList(entry.definition.memory)
                            }
                        }

                        if !entry.definition.recentWork.isEmpty {
                            detailSection(title: "RECENT WORK") {
                                bulletList(entry.definition.recentWork)
                            }
                        }

                        if !entry.definition.connectors.isEmpty {
                            detailSection(title: "CONNECTORS") {
                                chipCloud(entry.definition.connectors, icon: "link")
                            }
                        }

                        if entry.definition.memory.isEmpty && entry.definition.recentWork.isEmpty && entry.definition.connectors.isEmpty {
                            Text("No memory, recent work, or connectors recorded for this agent.")
                                .font(V2Theme.bodyRegular)
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(18)
            }
            .onChange(of: entry.id) { _, _ in
                selectedTab = .overview
            }
        }
        .frame(width: 420)
        .background(V2Theme.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(V2Theme.border).frame(width: 1)
        }
    }

    private func detailSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)
            content()
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func bulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 7) {
                    Circle()
                        .fill(V2Theme.textTertiary)
                        .frame(width: 4.5, height: 4.5)
                        .padding(.top, 6)
                    Text(item)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func chipCloud(_ values: [String], icon: String) -> some View {
        V2FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                V2Chip(
                    text: value,
                    color: V2Theme.textSecondary,
                    background: V2Theme.chipFill,
                    border: V2Theme.border,
                    systemImage: icon
                )
            }
        }
    }
}

// MARK: - Centered Full Agent Detail Modal Overlay (Double-Click Card / Row)

private struct V2AgentEditTurn: Identifiable, Equatable {
    let id: String
    let isUser: Bool
    let text: String
    let timestampLabel: String
}

struct V2AgentDetailOverlay: View {
    let entries: [V2AgentEntry]
    @Binding var currentAgentID: String
    var initialEditWithChat: Bool = false
    var onReloadAgents: (() -> Void)? = nil
    let onClose: () -> Void

    @State private var keyMonitor: Any?
    @State private var selectedTab: V2AgentPaneTab = .overview
    @State private var showEditChat = false
    @State private var editTurnsByAgent: [String: [V2AgentEditTurn]] = [:]
    @State private var editInputText = ""
    @State private var editComposerFocused = false
    @State private var editComposerFocusNonce = 0
    @State private var editComposerHeight: CGFloat = 34
    @State private var editSubmitting = false
    @State private var editError: String? = nil

    private var currentIndex: Int? {
        entries.firstIndex(where: { $0.id == currentAgentID })
    }

    private var currentEntry: V2AgentEntry? {
        if let idx = currentIndex { return entries[idx] }
        return entries.first
    }

    private var canGoPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0
    }

    private var canGoNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < entries.count
    }

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = proxy.size.width
            let totalHeight = proxy.size.height
            let arrowSize: CGFloat = 44
            let arrowGap: CGFloat = 14
            let outerMargin: CGFloat = 18
            let reservedHorizontal = 2 * (outerMargin + arrowSize + arrowGap)
            let maxCardWidth: CGFloat = showEditChat ? 1140 : 960
            let cardWidth = min(maxCardWidth, max(560, totalWidth - reservedHorizontal))
            let cardHeight = min(840, max(460, totalHeight - 48))

            ZStack {
                V2Theme.modalBackdrop
                    .frame(width: totalWidth, height: totalHeight)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if editComposerFocused || V2SwipeNavigator.isEditableTextInputFocused(in: NSApp.keyWindow) {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        } else {
                            onClose()
                        }
                    }

                if let entry = currentEntry {
                    HStack(alignment: .center, spacing: arrowGap) {
                        V2IconCircleButton(
                            systemImage: "chevron.left",
                            size: arrowSize,
                            iconSize: 17,
                            disabled: !canGoPrevious,
                            helpText: "Previous agent (←)"
                        ) {
                            goPrevious()
                        }

                        modalCard(for: entry)
                            .id(entry.id)
                            .frame(width: cardWidth, height: cardHeight)

                        V2IconCircleButton(
                            systemImage: "chevron.right",
                            size: arrowSize,
                            iconSize: 17,
                            disabled: !canGoNext,
                            helpText: "Next agent (→)"
                        ) {
                            goNext()
                        }
                    }
                    .position(x: totalWidth / 2, y: totalHeight / 2)
                }
            }
            .frame(width: totalWidth, height: totalHeight)
        }
        .ignoresSafeArea()
        .onAppear {
            if initialEditWithChat {
                showEditChat = true
                editComposerFocusNonce += 1
            }
            installKeyMonitor()
        }
        .onDisappear { removeKeyMonitor() }
    }

    private func modalCard(for entry: V2AgentEntry) -> some View {
        let shape = RoundedRectangle(cornerRadius: V2Theme.modalRadius, style: .continuous)

        return VStack(spacing: 0) {
            // Header bar
            HStack(spacing: 12) {
                V2AgentAvatarView(
                    agentName: entry.rawName.isEmpty ? entry.displayName : entry.rawName,
                    size: 42
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(entry.displayName)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(V2Theme.textPrimary)
                            .textSelection(.enabled)
                            .lineLimit(1)

                        if let idx = currentIndex, entries.count > 1 {
                            Text("\(idx + 1) / \(entries.count)")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(V2Theme.textTertiary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(V2Theme.pillTrackBackground, in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        Text(entry.platform)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(V2Theme.textSecondary)
                        if let model = entry.model, !model.isEmpty {
                            Text("·")
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(model)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        if entry.hasSeparateRawSlug {
                            Text("·")
                                .foregroundStyle(V2Theme.textTertiary)
                            Text(entry.rawName)
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                                .textSelection(.enabled)
                        }
                    }
                }

                Spacer()

                if showEditChat {
                    V2SecondaryButton(
                        title: "Hide Edit Chat",
                        systemImage: "bubble.left.and.text.bubble.right",
                        compact: true
                    ) {
                        withAnimation(V2Theme.snappy) {
                            showEditChat = false
                        }
                    }
                } else {
                    V2PrimaryButton(
                        title: "Edit with Chat",
                        systemImage: "bubble.left.and.text.bubble.right"
                    ) {
                        withAnimation(V2Theme.snappy) {
                            showEditChat = true
                            editComposerFocusNonce += 1
                        }
                    }
                    .help("Edit this agent's description, responsibilities, roles, memory, or schedule via chat")
                }

                if let openURL = entry.definition.openURL {
                    V2SecondaryButton(
                        title: openURL.isFileURL ? "Open definition" : "Open chat",
                        systemImage: openURL.isFileURL ? "doc.text" : "arrow.up.right.square",
                        compact: true
                    ) {
                        NSWorkspace.shared.open(openURL)
                    }
                }

                V2IconCircleButton(
                    systemImage: "xmark",
                    size: 30,
                    iconSize: 12,
                    helpText: "Close (Esc)"
                ) {
                    onClose()
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .background(V2Theme.surface)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    let overviewCount = entry.definition.responsibilities.count
                    let memoryCount = entry.definition.memory.count + entry.definition.recentWork.count

                    VStack(alignment: .leading, spacing: 10) {
                        // Role + Purpose outline pills
                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                            V2StyledChip(
                                text: entry.roleCategory.label,
                                tint: entry.roleCategory.tintColor,
                                style: .outline
                            )
                            ForEach(entry.purposes, id: \.self) { purpose in
                                V2StyledChip(
                                    text: purpose.label,
                                    tint: V2Theme.textSecondary,
                                    style: .outline,
                                    muted: true
                                )
                            }
                        }

                        // Midnight Underline Tab Bar (Overview | Memory & tools)
                        V2UnderlineTabBar(
                            items: [
                                .init(tab: .overview, title: V2AgentPaneTab.overview.label, count: overviewCount > 0 ? overviewCount : nil),
                                .init(tab: .memory, title: V2AgentPaneTab.memory.label, count: memoryCount > 0 ? memoryCount : nil)
                            ],
                            selection: $selectedTab,
                            showBottomDivider: false
                        )
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .background(V2Theme.surface)

                    Rectangle().fill(V2Theme.border).frame(height: 1)

                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 16) {
                            switch selectedTab {
                            case .overview:
                                if showEditChat {
                                    // Stacked single-column layout while editing side-by-side so everything reads clearly
                                    VStack(alignment: .leading, spacing: 14) {
                                        agentOverviewPrimarySections(for: entry)
                                        agentOverviewSideSections(for: entry)
                                    }
                                } else {
                                    HStack(alignment: .top, spacing: 16) {
                                        VStack(alignment: .leading, spacing: 14) {
                                            agentOverviewPrimarySections(for: entry)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .topLeading)

                                        if !entry.definition.routines.isEmpty || !entry.definition.skills.isEmpty {
                                            VStack(alignment: .leading, spacing: 14) {
                                                agentOverviewSideSections(for: entry)
                                            }
                                            .frame(width: 260, alignment: .topLeading)
                                        }
                                    }
                                }

                            case .memory:
                                if showEditChat {
                                    VStack(alignment: .leading, spacing: 14) {
                                        agentMemoryPrimarySections(for: entry)
                                        if !entry.definition.connectors.isEmpty {
                                            overlaySection(title: "CONNECTORS") {
                                                chipCloud(entry.definition.connectors, icon: "link")
                                            }
                                        }
                                    }
                                } else {
                                    HStack(alignment: .top, spacing: 16) {
                                        VStack(alignment: .leading, spacing: 14) {
                                            agentMemoryPrimarySections(for: entry)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .topLeading)

                                        if !entry.definition.connectors.isEmpty {
                                            overlaySection(title: "CONNECTORS") {
                                                chipCloud(entry.definition.connectors, icon: "link")
                                            }
                                            .frame(width: 260, alignment: .topLeading)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.top, 18)
                        .padding(.bottom, 28)
                    }
                    .background(V2Theme.surface)
                    .clipped()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showEditChat {
                    Rectangle().fill(V2Theme.border).frame(width: 1)
                    agentEditChatColumn(for: entry)
                        .frame(width: 390)
                        .frame(maxHeight: .infinity)
                        .background(V2Theme.surface)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onChange(of: entry.id) { _, _ in
                selectedTab = .overview
                editError = nil
            }
        }
        .background(V2Theme.surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
        .shadow(color: V2Theme.modalShadow, radius: 24, y: 10)
    }

    @ViewBuilder
    private func agentOverviewPrimarySections(for entry: V2AgentEntry) -> some View {
        if !entry.fullSummary.isEmpty {
            overlaySection(title: "WHAT IT DOES") {
                Text(entry.fullSummary)
                    .font(V2Theme.bodyRegular)
                    .foregroundStyle(V2Theme.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        if let boundary = entry.boundary, !boundary.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V2Theme.revisionOrange)
                    Text("BOUNDARY")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(V2Theme.revisionOrange)
                }
                Text(boundary)
                    .font(.system(size: 13))
                    .foregroundStyle(V2Theme.textSecondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(V2Theme.border, lineWidth: 1)
            )
        }

        if !entry.definition.responsibilities.isEmpty {
            overlaySection(title: "RESPONSIBILITIES") {
                bulletList(entry.definition.responsibilities)
            }
        }
    }

    @ViewBuilder
    private func agentOverviewSideSections(for entry: V2AgentEntry) -> some View {
        if !entry.definition.routines.isEmpty {
            overlaySection(title: "SCHEDULED ROUTINES") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(entry.definition.routines.enumerated()), id: \.offset) { _, routine in
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(routine.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textPrimary)
                                .textSelection(.enabled)
                            Text(routine.schedule)
                                .font(.system(size: 11.5))
                                .foregroundStyle(V2Theme.textSecondary)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(V2Theme.border, lineWidth: 1)
                        )
                    }
                }
            }
        }
        if !entry.definition.skills.isEmpty {
            overlaySection(title: entry.platform == "Claude" ? "TOOLS" : "SKILLS") {
                chipCloud(entry.definition.skills, icon: "wrench")
            }
        }
    }

    @ViewBuilder
    private func agentMemoryPrimarySections(for entry: V2AgentEntry) -> some View {
        if !entry.definition.memory.isEmpty {
            overlaySection(title: "MEMORY & RULES") {
                bulletList(entry.definition.memory)
            }
        }
        if !entry.definition.recentWork.isEmpty {
            overlaySection(title: "RECENT WORK") {
                bulletList(entry.definition.recentWork)
            }
        }
        if entry.definition.memory.isEmpty && entry.definition.recentWork.isEmpty {
            Text("No memory or recent work recorded yet.")
                .font(V2Theme.bodyRegular)
                .foregroundStyle(V2Theme.textTertiary)
        }
    }

    // MARK: - Edit Agent with Chat Column

    private func agentEditChatColumn(for entry: V2AgentEntry) -> some View {
        let turns = editTurnsByAgent[entry.id] ?? []
        let canSend = !editSubmitting && !editInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let starters = [
            "Update what this agent does and its core role",
            "Add a new responsibility to this agent",
            "Add a permanent rule to this agent's memory",
            "Update its schedule, tools, or boundaries"
        ]

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                V2ChatSpeakerAvatarView(speakerName: "Chief of Staff", size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Edit with Chat")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                    Text("Describe changes to role, responsibilities, or memory")
                        .font(.system(size: 10.5))
                        .foregroundStyle(V2Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let onReloadAgents {
                    V2TopBarIconButton(
                        systemImage: "arrow.clockwise",
                        size: 26,
                        iconSize: 11,
                        helpText: "Reload agent profile from disk"
                    ) {
                        onReloadAgents()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(V2Theme.border).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if turns.isEmpty && !editSubmitting {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Tell me what you want to change on \(entry.displayName). I will update its definition, responsibilities, roles, or memory directly.")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .lineSpacing(3.5)
                                    .fixedSize(horizontal: false, vertical: true)

                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(starters, id: \.self) { prompt in
                                        Button {
                                            editInputText = prompt
                                            editComposerFocusNonce += 1
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(V2Theme.focusBlue)
                                                Text(prompt)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .foregroundStyle(V2Theme.textPrimary)
                                                    .multilineTextAlignment(.leading)
                                                Spacer(minLength: 0)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 8)
                                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        } else {
                            ForEach(turns) { turn in
                                if turn.isUser {
                                    HStack {
                                        Spacer(minLength: 36)
                                        VStack(alignment: .trailing, spacing: 3) {
                                            Text(turn.text)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(V2Theme.textPrimary)
                                                .lineSpacing(3.5)
                                                .textSelection(.enabled)
                                                .padding(.horizontal, 11)
                                                .padding(.vertical, 8)
                                                .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                                            Text("You · \(turn.timestampLabel)")
                                                .font(V2Theme.micro)
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                    }
                                } else {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            V2ChatSpeakerAvatarView(speakerName: "Chief of Staff", size: 20)
                                            Text("Chief of Staff")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(V2Theme.textPrimary)
                                            Text("· \(turn.timestampLabel)")
                                                .font(V2Theme.micro)
                                                .foregroundStyle(V2Theme.textTertiary)
                                        }
                                        V2StructuredChatBody(rawProse: turn.text, agentName: "Chief of Staff", compact: true)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                            .padding(.leading, 26)
                                    }
                                }
                            }

                            if editSubmitting {
                                HStack(spacing: 8) {
                                    V2ChatSpeakerAvatarView(speakerName: "Chief of Staff", size: 20)
                                    HStack(spacing: 7) {
                                        ProgressView().controlSize(.mini).tint(V2Theme.focusBlue)
                                        Text("Updating \(entry.displayName)…")
                                            .font(V2Theme.micro)
                                            .foregroundStyle(V2Theme.textSecondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(V2Theme.border, lineWidth: 1))
                                }
                            }
                        }

                        if let editError {
                            Text(editError)
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.dangerRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("agent-edit-chat-bottom")
                    }
                    .padding(16)
                }
                .background(V2Theme.surface)
                .clipped()
                .onChange(of: turns.count) { _, _ in
                    withAnimation(V2Theme.snappy) {
                        proxy.scrollTo("agent-edit-chat-bottom", anchor: .bottom)
                    }
                }
            }

            Rectangle().fill(V2Theme.border).frame(height: 1)

            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    V2MultilineComposer(
                        text: $editInputText,
                        isFocused: $editComposerFocused,
                        focusNonce: editComposerFocusNonce,
                        isEnabled: !editSubmitting,
                        minHeight: 34,
                        maxHeight: 116,
                        measuredHeight: $editComposerHeight,
                        onSubmit: {
                            if canSend {
                                sendAgentEditChat(for: entry)
                            }
                        }
                    )
                    .frame(height: editComposerHeight)

                    if editInputText.isEmpty {
                        Text("Edit role, responsibilities, memory…")
                            .font(.system(size: 13))
                            .foregroundStyle(V2Theme.textTertiary)
                            .padding(.leading, 9)
                            .padding(.top, 7)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }

                Button {
                    if canSend {
                        sendAgentEditChat(for: entry)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(canSend ? V2Theme.primaryFill : V2Theme.surface)
                            .overlay(Circle().strokeBorder(canSend ? Color.clear : V2Theme.border, lineWidth: 1))
                            .frame(width: 28, height: 28)
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(canSend ? V2Theme.primaryForeground : V2Theme.textTertiary)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .padding(.bottom, 3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(editComposerFocused ? V2Theme.focusBlue.opacity(0.85) : V2Theme.borderStrong, lineWidth: editComposerFocused ? 1.25 : 1)
            )
            .padding(12)
        }
    }

    private func sendAgentEditChat(for entry: V2AgentEntry) {
        let userInstruction = editInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userInstruction.isEmpty, !editSubmitting else { return }

        let nowLabel = V2ConnectionsHelper.localShortTime(Date())
        let agentKey = entry.id
        editTurnsByAgent[agentKey, default: []].append(
            V2AgentEditTurn(
                id: "u-\(UUID().uuidString)",
                isUser: true,
                text: userInstruction,
                timestampLabel: nowLabel
            )
        )
        editInputText = ""
        editError = nil
        editSubmitting = true

        let defPath = (entry.definition.openURL?.isFileURL == true) ? entry.definition.openURL!.path : nil
        let responsibilitiesList = entry.definition.responsibilities.isEmpty
            ? "(none listed)"
            : entry.definition.responsibilities.map { "- \($0)" }.joined(separator: "\n")
        let memoryList = entry.definition.memory.isEmpty
            ? "(none listed)"
            : entry.definition.memory.map { "- \($0)" }.joined(separator: "\n")

        let prompt = """
        Update agent definition directly per Your request.
        Agent: \(entry.displayName) (raw name: \(entry.rawName), platform: \(entry.platform))
        Role category: \(entry.roleCategory.label)
        Definition path: \(defPath ?? "Managed in agent directory / .taskboard")
        Current summary: \(entry.fullSummary.prefix(600))
        Current responsibilities:
        \(responsibilitiesList)
        Current memory & rules:
        \(memoryList)

        Your requested edit:
        \(userInstruction)

        Apply this edit to the agent's definition / responsibilities / memory / roles cleanly and reply concisely with what was updated.
        """

        Task {
            do {
                let response = try await V2ChiefService.shared.ask(
                    text: prompt,
                    pageID: nil,
                    isTest: false
                )
                let replyText = (response.reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? response.reply!
                    : "Updated \(entry.displayName). Reloading profile now."
                await MainActor.run {
                    editTurnsByAgent[agentKey, default: []].append(
                        V2AgentEditTurn(
                            id: "a-\(UUID().uuidString)",
                            isUser: false,
                            text: replyText,
                            timestampLabel: V2ConnectionsHelper.localShortTime(Date())
                        )
                    )
                    editSubmitting = false
                    onReloadAgents?()
                }
            } catch {
                await MainActor.run {
                    editSubmitting = false
                    editError = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private func leftSections(for entry: V2AgentEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !entry.definition.responsibilities.isEmpty {
                overlaySection(title: "RESPONSIBILITIES") {
                    bulletList(entry.definition.responsibilities)
                }
            }
            if !entry.definition.routines.isEmpty {
                overlaySection(title: "SCHEDULED ROUTINES") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(entry.definition.routines.enumerated()), id: \.offset) { _, routine in
                            VStack(alignment: .leading, spacing: 2.5) {
                                Text(routine.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .textSelection(.enabled)
                                Text(routine.schedule)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(V2Theme.textSecondary)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(V2Theme.border, lineWidth: 1)
                            )
                        }
                    }
                }
            }
            if !entry.definition.memory.isEmpty {
                overlaySection(title: "MEMORY & RULES") {
                    bulletList(entry.definition.memory)
                }
            }
        }
    }

    @ViewBuilder
    private func rightSections(for entry: V2AgentEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if !entry.definition.connectors.isEmpty {
                overlaySection(title: "CONNECTORS") {
                    chipCloud(entry.definition.connectors, icon: "link")
                }
            }
            if !entry.definition.skills.isEmpty {
                overlaySection(title: entry.platform == "Claude" ? "TOOLS" : "SKILLS") {
                    chipCloud(entry.definition.skills, icon: "wrench")
                }
            }
            if !entry.definition.recentWork.isEmpty {
                overlaySection(title: "RECENT WORK") {
                    bulletList(entry.definition.recentWork)
                }
            }
        }
    }

    private func overlaySection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V2Theme.border, lineWidth: 1)
        )
    }

    private func bulletList(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 7) {
                    Circle()
                        .fill(V2Theme.textTertiary)
                        .frame(width: 4.5, height: 4.5)
                        .padding(.top, 6)
                    Text(item)
                        .font(.system(size: 12.5))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func chipCloud(_ values: [String], icon: String) -> some View {
        V2FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                V2Chip(
                    text: value,
                    color: V2Theme.textSecondary,
                    background: V2Theme.chipFill,
                    border: V2Theme.border,
                    systemImage: icon
                )
            }
        }
    }

    private func goPrevious() {
        guard let idx = currentIndex, idx > 0 else { return }
        withAnimation(V2Theme.snappy) {
            currentAgentID = entries[idx - 1].id
        }
    }

    private func goNext() {
        guard let idx = currentIndex, idx + 1 < entries.count else { return }
        withAnimation(V2Theme.snappy) {
            currentAgentID = entries[idx + 1].id
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if V2SwipeNavigator.isEditableTextInputFocused(in: NSApp.keyWindow) {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard mods.isEmpty else { return event }
            switch event.keyCode {
            case 53: // Escape
                onClose()
                return nil
            case 123: // Left arrow
                if canGoPrevious { goPrevious() }
                return nil
            case 124: // Right arrow
                if canGoNext { goNext() }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}
#endif
