import Foundation
import Observation
import Shared

// MARK: - Local-First Taste Lab Store (Atomic JSON + Auto-Compiled ~/.taskboard/memory/design-and-voice-dna.md)

@MainActor
@Observable
final class V2TasteLabStore {
    var votes: [String: V2ABVote] = [:]
    var customComparisons: [V2ABComparison] = []
    var lastSavedAt: String?
    var generating: Bool = false
    var statusBanner: String?

    private let votesFileURL: URL
    private let dnaMarkdownURL: URL
    private let syncToRemote: Bool

    var allComparisons: [V2ABComparison] {
        V2TasteLabCatalog.all + customComparisons
    }

    var totalComparisons: Int { allComparisons.count }
    var votedCount: Int { allComparisons.filter { votes[$0.id] != nil }.count }
    var remainingCount: Int { max(0, totalComparisons - votedCount) }

    init(
        votesFileURL: URL? = nil,
        dnaMarkdownURL: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.syncToRemote = (votesFileURL == nil && dnaMarkdownURL == nil)
        self.votesFileURL = votesFileURL ?? home
            .appendingPathComponent("Library/Application Support/TaskBoard/design-voice-ab-votes.json")
        self.dnaMarkdownURL = dnaMarkdownURL ?? BrainConfig.current.brainHome
            .appendingPathComponent("memory/design-and-voice-dna.md")
        load()
    }

    func vote(for comparisonID: String) -> V2ABVote? {
        votes[comparisonID]
    }

    func comparisons(for domain: V2TasteDomain?) -> [V2ABComparison] {
        guard let domain else { return allComparisons }
        return allComparisons.filter { $0.domain == domain }
    }

    func unvotedComparisons(for domain: V2TasteDomain?) -> [V2ABComparison] {
        comparisons(for: domain).filter { votes[$0.id] == nil }
    }

    func completedComparisons(for domain: V2TasteDomain?) -> [V2ABComparison] {
        comparisons(for: domain).filter { votes[$0.id] != nil }
    }

    @discardableResult
    func recordVote(
        for comparison: V2ABComparison,
        side: String,
        whyNote: String
    ) -> (vote: V2ABVote, isFirstVote: Bool) {
        let cleanSide = side.uppercased() == "B" ? "B" : "A"
        let chosen = cleanSide == "B" ? comparison.optionB : comparison.optionA
        let sanitizedWhy = Self.sanitizeText(whyNote)
        let isFirst = votes[comparison.id] == nil

        let entry = V2ABVote(
            comparisonID: comparison.id,
            domain: comparison.domain,
            axis: comparison.axis,
            chosenSide: cleanSide,
            chosenTitle: chosen.title,
            derivedRule: Self.sanitizeText(chosen.derivedRule),
            whyNote: sanitizedWhy,
            votedAt: Self.isoNow()
        )
        votes[comparison.id] = entry
        lastSavedAt = entry.votedAt
        persist()
        return (entry, isFirst)
    }

    func clearVote(for comparisonID: String) {
        votes.removeValue(forKey: comparisonID)
        persist()
    }

    func compiledDNAMarkdown() -> String {
        Self.compileMarkdown(votes: votes, allComparisons: allComparisons)
    }

    /// Generates 3 brand-new personalized A/B challenges locally via `~/.local/bin/claude -p --tools ""`
    /// calibrated directly from Your recorded Taste Lab votes and "Why" notes!
    func generateFreshPairs(domain: V2TasteDomain?) async -> Int {
        guard !generating else { return 0 }
        generating = true
        statusBanner = nil

        let existingAxes = allComparisons.map(\.axis).joined(separator: "; ")
        let dnaSnippet = String(compiledDNAMarkdown().prefix(2400))
        let requestedDomain = domain

        let freshRaw = await Task.detached(priority: .userInitiated) {
            Self.runLocalABGenerator(
                domain: requestedDomain,
                existingAxes: existingAxes,
                dnaContext: dnaSnippet
            )
        }.value

        generating = false
        if !freshRaw.isEmpty {
            let existingIDs = Set(allComparisons.map(\.id))
            let unique = freshRaw.filter { !existingIDs.contains($0.id) }
            if !unique.isEmpty {
                customComparisons.append(contentsOf: unique)
                persist()
                statusBanner = "Loaded \(unique.count) fresh DNA-calibrated A/B challenge\(unique.count == 1 ? "" : "s")!"
                return unique.count
            }
        }
        statusBanner = "Couldn't generate fresh A/B challenges right now. Check local Claude CLI and retry."
        return 0
    }

    // MARK: - Persistence (Atomic, Zero-SSH Dependency)

    private func load() {
        guard let data = try? Data(contentsOf: votesFileURL),
              let payload = try? JSONDecoder().decode(V2TasteLabPersistencePayload.self, from: data) else {
            return
        }
        votes = payload.votes
        customComparisons = payload.customComparisons ?? []
        lastSavedAt = payload.updatedAt
    }

    private func persist() {
        let now = Self.isoNow()
        let payload = V2TasteLabPersistencePayload(
            version: 2,
            updatedAt: now,
            votes: votes,
            customComparisons: customComparisons
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // 1. Atomic JSON vote log
        do {
            try FileManager.default.createDirectory(
                at: votesFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try encoder.encode(payload)
            try data.write(to: votesFileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: votesFileURL.path)
        } catch {
            // Non-fatal in sandbox/test edge cases
        }

        // 2. Atomic compiled markdown into ~/.taskboard/memory/design-and-voice-dna.md
        let md = Self.compileMarkdown(votes: votes, allComparisons: allComparisons)
        do {
            try FileManager.default.createDirectory(
                at: dnaMarkdownURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(md.utf8).write(to: dnaMarkdownURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dnaMarkdownURL.path)
        } catch {
            // Non-fatal
        }

        // 3. Push immediately in background to Brain host so all 11 autonomous agents inherit Taste DNA right away
        if syncToRemote {
            Self.syncDNAToRemoteInBackground(markdown: md)
        }
    }

    nonisolated private static func syncDNAToRemoteInBackground(markdown: String) {
        #if os(macOS)
        guard BrainConfig.current.remoteEnabled else { return }
        let payload = Data(markdown.utf8)
        Task.detached(priority: .utility) {
            BrainTransport.mirrorBrainFileIfRemote(relativePath: "memory/design-and-voice-dna.md", data: payload)
        }
        #endif
    }

    nonisolated static func sanitizeText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func compileMarkdown(
        votes: [String: V2ABVote],
        allComparisons: [V2ABComparison] = V2TasteLabCatalog.all
    ) -> String {
        var lines: [String] = [
            "# Visual Design & Voice DNA (Live A/B Preferences)",
            "",
            "Auto-compiled from TaskBoard Taste Lab A/B picks and your explanations. Every connected agent inherits these rules when designing UIs, websites, HTML previews, motion, articles, emails, and Slack messages.",
            "",
            "## Baseline Design Defaults",
            "- Crisp flat surfaces: Light-first `#FFFFFF` / `#FAFAFA`, `#1C1917` ink, `#545D6C` muted, 1px hairline borders, clean sans + mono typography, tabular figures in tables, calm ease-out reveals.",
            "- Zero decorative 3px left accent stripes (`border-left`), zero dead whitespace, equal-height sibling cards, real brand favicons, plain concise writing.",
            ""
        ]

        let sections: [(V2TasteDomain, String)] = [
            (.visualUI, "## Visual UI & Surface Rules"),
            (.websiteInspiration, "## Website Layout & Visual Inspiration Rules"),
            (.motion, "## Motion & Interaction Rules"),
            (.contentWriting, "## Content Writing & SEO/GEO Copy Rules"),
            (.emailTone, "## Email Writing & Tone Rules"),
            (.slackTone, "## Slack Communication Rules"),
        ]

        let orderedIDs = allComparisons.map(\.id)
        let knownSet = Set(orderedIDs)
        let extraIDs = votes.keys.filter { !knownSet.contains($0) }.sorted()
        let fullOrder = orderedIDs + extraIDs

        for (domain, heading) in sections {
            let domainVotes = fullOrder
                .compactMap { votes[$0] }
                .filter { $0.domain == domain }
            guard !domainVotes.isEmpty else { continue }
            lines.append(heading)
            for v in domainVotes {
                var bullet = "- **\(sanitizeText(v.axis))** (Picked \(v.chosenSide): \(sanitizeText(v.chosenTitle))): \(sanitizeText(v.derivedRule))"
                if !v.whyNote.isEmpty {
                    bullet += " | Your why: \"\(sanitizeText(v.whyNote))\""
                }
                lines.append(bullet)
            }
            lines.append("")
        }

        if votes.isEmpty {
            lines.append("## Calibrated A/B Picks")
            lines.append("- No Taste Lab A/B votes recorded yet. Open TaskBoard -> Learning -> Taste Lab to calibrate.")
            lines.append("")
        }

        return sanitizeText(lines.joined(separator: "\n")) + "\n"
    }

    // MARK: - Local AI CLI Fresh A/B Generator

    private struct RawGeneratedOption: Decodable {
        let title: String
        let subtitle: String
        let tokenTags: [String]
        let derivedRule: String
        let channel: String
        let headerTo: String
        let subject: String?
        let body: String
        let senderNote: String
    }

    private struct RawGeneratedPair: Decodable {
        let id: String
        let domain: String
        let axis: String
        let prompt: String
        let whyItMatters: String
        let quickReasons: [String]
        let optionA: RawGeneratedOption
        let optionB: RawGeneratedOption
    }

    nonisolated private static func runLocalABGenerator(
        domain: V2TasteDomain?,
        existingAxes: String,
        dnaContext: String
    ) -> [V2ABComparison] {
        let userName = BrainConfig.current.userName
        let targetInstruction: String
        if let domain {
            switch domain {
            case .contentWriting:
                targetInstruction = "Generate all 3 in domain \"contentWriting\" (channel: \"Article\"): realistic product blog, comparison, or documentation A/B snippets."
            case .emailTone:
                targetInstruction = "Generate all 3 in domain \"emailTone\" (channel: \"Email\"): realistic founder/operator email A/B drafts refining outreach, renewals, or partner intros."
            case .slackTone:
                targetInstruction = "Generate all 3 in domain \"slackTone\" (channel: \"Slack\"): realistic team or partner Slack message A/B drafts."
            case .visualUI, .websiteInspiration, .motion:
                targetInstruction = "Generate 3 sharp domain \"contentWriting\" or \"emailTone\" A/B pairs testing website hero headline/subheadline copy, landing-page comparison copy, and conversion CTAs."
            }
        } else {
            targetInstruction = "Generate a mix of 3 fresh A/B pairs across \"contentWriting\" (channel: \"Article\"), \"emailTone\" (channel: \"Email\"), and \"slackTone\" (channel: \"Slack\") building on existing Taste DNA."
        }

        let prompt = """
        Generate exactly 3 fresh, realistic A/B preference comparisons for \(userName).
        \(targetInstruction)

        Existing Taste DNA (build next-level refinements based on recorded preferences):
        \(dnaContext)

        Do NOT repeat these existing axes: \(String(existingAxes.prefix(1200)))
        Keep each body concise (3-6 lines) and genuinely interesting to choose between.
        Return ONLY a valid JSON array of 3 objects with this exact schema:
        [
          {
            "id": "gen-ab-<6chars>",
            "domain": "contentWriting" | "emailTone" | "slackTone",
            "axis": "Short axis title",
            "prompt": "Sharp 1-line question",
            "whyItMatters": "1 sentence on what agents will change",
            "quickReasons": ["short chip 1", "short chip 2", "short chip 3"],
            "optionA": {
              "title": "Option A name",
              "subtitle": "1-line description",
              "tokenTags": ["tag1", "tag2", "tag3"],
              "derivedRule": "Imperative standing rule for all agents",
              "channel": "Article" | "Email" | "Slack",
              "headerTo": "Recipient or H2 context",
              "subject": "Subject or sub-label (or null for Slack)",
              "body": "3-6 lines of crisp realistic text",
              "senderNote": "short footer label"
            },
            "optionB": {
              "title": "Option B name",
              "subtitle": "1-line description",
              "tokenTags": ["tag1", "tag2", "tag3"],
              "derivedRule": "Imperative standing rule for all agents",
              "channel": "Article" | "Email" | "Slack",
              "headerTo": "Recipient or H2 context",
              "subject": "Subject or sub-label (or null for Slack)",
              "body": "3-6 lines of crisp realistic text",
              "senderNote": "short footer label"
            }
          }
        ]
        """

        let res = BrainTransport.runBrainBin(
            "taskboard-chat-stdin",
            args: ["fast", "50"],
            stdinData: Data(prompt.utf8),
            timeoutSeconds: 55
        )
        guard res.ok,
              let raw = String(data: res.stdout, encoding: .utf8),
              let start = raw.firstIndex(of: "["),
              let end = raw.lastIndex(of: "]"),
              start <= end else { return [] }
        let slice = Data(raw[start...end].utf8)
        guard let decoded = try? JSONDecoder().decode([RawGeneratedPair].self, from: slice) else {
            return []
        }

        return decoded.map { item in
            let resolvedDomain = V2TasteDomain(rawValue: item.domain) ?? .contentWriting
            let optA = V2ABOption(
                side: "A",
                title: sanitizeText(item.optionA.title),
                subtitle: sanitizeText(item.optionA.subtitle),
                tokenTags: item.optionA.tokenTags.map(sanitizeText),
                derivedRule: sanitizeText(item.optionA.derivedRule),
                preview: .message(V2MessagePreview(
                    channel: sanitizeText(item.optionA.channel),
                    headerTo: sanitizeText(item.optionA.headerTo),
                    subject: item.optionA.subject.map(sanitizeText),
                    body: sanitizeText(item.optionA.body),
                    senderNote: sanitizeText(item.optionA.senderNote)
                ))
            )
            let optB = V2ABOption(
                side: "B",
                title: sanitizeText(item.optionB.title),
                subtitle: sanitizeText(item.optionB.subtitle),
                tokenTags: item.optionB.tokenTags.map(sanitizeText),
                derivedRule: sanitizeText(item.optionB.derivedRule),
                preview: .message(V2MessagePreview(
                    channel: sanitizeText(item.optionB.channel),
                    headerTo: sanitizeText(item.optionB.headerTo),
                    subject: item.optionB.subject.map(sanitizeText),
                    body: sanitizeText(item.optionB.body),
                    senderNote: sanitizeText(item.optionB.senderNote)
                ))
            )
            return V2ABComparison(
                id: item.id.isEmpty ? "gen-ab-\(UUID().uuidString.prefix(6).lowercased())" : sanitizeText(item.id),
                domain: resolvedDomain,
                axis: sanitizeText(item.axis),
                prompt: sanitizeText(item.prompt),
                whyItMatters: sanitizeText(item.whyItMatters),
                quickReasons: item.quickReasons.map(sanitizeText),
                optionA: optA,
                optionB: optB
            )
        }
    }

    private static func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }
}
