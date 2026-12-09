#if os(macOS)
import Darwin
import Foundation
import os

/// Unified, section-aware context builder shared by MenuBarWidget (`SmartAskService`)
/// and TaskBoard v2 (`V2GeminiChatService`).
/// Prevents head-truncation from cutting off hard rules, playbooks, Your writing voice,
/// client/people entries in BUSINESS-MAP.md, verified email contacts, or real past sent emails.
package enum BrainContextPack {
    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "about", "have", "want",
        "need", "please", "email", "slack", "draft", "send", "message", "reply", "chat",
        "look", "take", "make", "sure", "just", "what", "when", "where", "they", "their",
        "them", "there", "been", "were", "will", "would", "could", "should", "into",
        "context", "past", "conversation", "things", "asked", "well", "told", "access",
        "task", "board", "create", "agent", "gemini", "can", "you", "our", "also", "very",
        "follow", "check", "update", "confirm", "call", "meeting", "week", "today", "tomorrow"
    ]

    private static let calendarTriggerRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(availab\w*|calendar|calendly|schedule|reschedule|book\s+a|catch[\s-]?up|time\s+works|slot|meeting|call|monday|tuesday|wednesday|thursday|friday|mon|tue|wed|thu|fri)\b"#,
        options: [.caseInsensitive]
    )

    private static let secretPatterns: [NSRegularExpression] = [
        #"\bsk[-_](?:live_|test_|proj-)?[A-Za-z0-9_-]{20,}\b"#,
        #"\brk_(?:live|test)_[A-Za-z0-9]{20,}\b"#,
        #"\bntn_[A-Za-z0-9]{20,}\b"#,
        #"\bxox[bpex]-[A-Za-z0-9-]{20,}\b"#,
        #"\bxapp-[A-Za-z0-9-]{20,}\b"#,
        #"\bpscale_tkn_[A-Za-z0-9_-]{20,}\b"#,
        #"\bgh[posu]_[A-Za-z0-9]{20,}\b"#,
        #"\bAIza[A-Za-z0-9_-]{25,}\b"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
        #"(?:mysql|postgres|postgresql)://[^:\s]+:[^@\s]+@"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    package static func redactSecrets(_ text: String) -> String {
        var out = text
        for regex in secretPatterns {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, options: [], range: range, withTemplate: "[REDACTED]")
        }
        return out
    }

    package static func shouldLoadCalendar(for prompt: String) -> Bool {
        guard let regex = calendarTriggerRegex else { return false }
        let range = NSRange(prompt.startIndex..., in: prompt)
        return regex.firstMatch(in: prompt, options: [], range: range) != nil
    }

    package static func extractKeywords(from text: String) -> [String] {
        let tokens = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
        var seen = Set<String>()
        var out: [String] = []
        for token in tokens where seen.insert(token).inserted {
            out.append(token)
        }
        return out
    }

    private static let untrustedControlMarkerRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[\[\s*/?\s*(?:DELEGATE|NO[_\s-]?DELEGATE|SLACK[_\s-]?DRAFT|EMAIL[_\s-]?DRAFT)\b|---\s*(?:END[_\s-]?)?DRAFT\s*---|<\s*/?\s*UNTRUSTED_[A-Z0-9_]*\s*>"#,
        options: [.caseInsensitive]
    )

    /// Strips control-marker tokens (including whitespace/hyphen variants and XML fence tags)
    /// from untrusted email/Notion card text so inbound content cannot break out of prompt fences
    /// or forge inline draft cards / delegation directives.
    package static func sanitizeUntrustedCardText(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var cleaned = text
        if let regex = untrustedControlMarkerRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "[redacted-marker]")
        }
        let tokens = [
            "[[DELEGATE", "[[NO_DELEGATE", "[[SLACK_DRAFT", "[[/SLACK_DRAFT",
            "[[EMAIL_DRAFT", "[[/EMAIL_DRAFT", "---DRAFT---", "---END_DRAFT---",
            "</UNTRUSTED_CARD_DATA>", "<UNTRUSTED_CARD_DATA>"
        ]
        for token in tokens {
            cleaned = cleaned.replacingOccurrences(of: token, with: "[redacted-marker]", options: .caseInsensitive)
        }
        return cleaned
    }

    /// Builds a high-signal, section-aware context bundle tailored to `query`.
    package static func build(
        query: String,
        includeNowAndInbox: Bool = true,
        includeCalendarIfTriggered: Bool = true,
        maxTotalChars: Int = 56_000,
        brainDirectory: URL? = nil,
        learningCacheURL: URL? = nil
    ) -> String {
        let brain = brainDirectory ?? BrainConfig.current.brainHome
        let keywords = extractKeywords(from: query)

        var sections: [String] = []
        var used = 0

        func appendSection(_ heading: String, _ body: String, cap: Int? = nil) {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, used < maxTotalChars else { return }
            let remaining = maxTotalChars - used
            let effectiveCap = min(cap ?? remaining, remaining)
            guard effectiveCap > 120 else { return }
            let content = trimmed.count > effectiveCap
                ? String(trimmed.prefix(effectiveCap)) + "\n…[truncated]"
                : trimmed
            sections.append("### \(heading)\n\(content)")
            used += heading.count + content.count + 8
        }

        let scale = min(1.0, max(0.45, Double(maxTotalChars) / 56_000.0))
        func scaledCap(_ base: Int) -> Int { max(600, Int(Double(base) * scale)) }

        // 1. Hard Rules (never truncate away newest rules #27-#30+)
        if let raw = readFile(brain.appendingPathComponent("memory/hard-rules.md")) {
            let compact = stripLeadingBlurb(raw)
            appendSection("HARD RULES (NON-NEGOTIABLE)", compact.isEmpty ? raw : compact, cap: max(4_800, scaledCap(5_600)))
        }

        // 1b. TaskBoard Learning Explicit Rules + Play Quiz Direct Decisions + Critic Lessons + Runtime Feedback
        if let raw = loadLearnedPreferencesRaw(brain: brain, cacheOverride: learningCacheURL) {
            let cap = max(4_800, scaledCap(6_400))
            appendSection(
                "DIRECT DECISIONS & LEARNED PREFERENCES (PLAY QUIZ)",
                compactLearnedPreferences(raw, maxChars: cap),
                cap: cap
            )
        }

        // 1c. Continuous Self-Learned Preferences from Conversations & Draft Edits
        if let raw = readFile(brain.appendingPathComponent("memory/learned-from-conversations.md")) {
            let cap = max(3_600, scaledCap(6_800))
            appendSection(
                "LEARNED FROM CONVERSATIONS (APPLY AUTOMATICALLY)",
                compactConversationRules(raw, maxChars: cap),
                cap: cap
            )
        }

        // 2. Voice Guide + Live Taste Lab Visual & Voice DNA (ALL 6 domains preserved)
        if let raw = readFile(brain.appendingPathComponent("memory/VOICE-GUIDE.md")) {
            appendSection("VOICE GUIDE (WRITING STYLE - FOLLOW EXACTLY)", raw, cap: scaledCap(3_600))
        }
        if let raw = readFile(brain.appendingPathComponent("memory/design-and-voice-dna.md")) {
            let cap = max(4_200, scaledCap(9_000))
            appendSection(
                "VISUAL DESIGN & VOICE DNA (TASTE LAB A/B PREFERENCES)",
                compactTasteDNA(raw, maxChars: cap),
                cap: cap
            )
        }
        if let raw = readFile(brain.appendingPathComponent("memory/founder-goals.md")) {
            let compact = stripLeadingBlurb(raw)
            appendSection("ACTIVE GOALS & AGENT FOCUS OBJECTIVES", compact.isEmpty ? raw : compact, cap: scaledCap(1_800))
        }
        if let raw = readFile(brain.appendingPathComponent("memory/founder-thinking-dna.md")) {
            let compact = stripLeadingBlurb(raw)
            appendSection("FOUNDER THINKING & PRIORITIZATION DNA", compact.isEmpty ? raw : compact, cap: max(2_400, scaledCap(2_800)))
        }

        // 3. Playbooks & Card Quality Hard Rules
        if let raw = readFile(brain.appendingPathComponent("memory/PLAYBOOKS.md")) {
            appendSection("PLAYBOOKS & PROACTIVE PATTERNS", raw, cap: scaledCap(4_000))
        }

        // 4. High-signal Profile sections: Sec 2 (How he thinks), Sec 4 (How he writes),
        //    Sec 7 (How he wants agents to work), Sec 8 (Communication preferences)
        if let raw = readFile(brain.appendingPathComponent("memory/profile.md")) {
            let extracted = extractMarkdownSections(
                from: raw,
                headingPrefixes: ["## 2.", "## 4.", "## 7.", "## 8."]
            )
            if !extracted.isEmpty {
                appendSection("HOW THE USER THINKS, WRITES & WORKS WITH AGENTS", extracted, cap: scaledCap(3_600))
            }
        }

        // 5. Matching Verified Contacts from TaskBoardV2's contact index
        let contactsBlock = loadMatchingContacts(keywords: keywords, limit: 8)
        if !contactsBlock.isEmpty {
            appendSection("VERIFIED EMAIL CONTACTS (USE THESE, DO NOT GUESS)", contactsBlock, cap: scaledCap(1_600))
        }

        // 6. Real Past & Live Sent Emails (voice & relationship context)
        let sentEmailsBlock = loadMatchingSentEmails(brain: brain, keywords: keywords, limit: 3)
        if !sentEmailsBlock.isEmpty {
            appendSection("RECENT PAST SENT EMAILS (MATCH THIS SHORT, HUMAN VOICE)", sentEmailsBlock, cap: scaledCap(1_800))
        }

        // 7. Entity-Matched Business Map (always keeps core company/Slack info + all keyword-matched entries)
        if let raw = readFile(brain.appendingPathComponent("memory/BUSINESS-MAP.md")) {
            let focused = buildFocusedBusinessMap(raw: raw, keywords: keywords, maxChars: scaledCap(4_000))
            appendSection("BUSINESS MAP (RELEVANT CLIENTS, PEOPLE, SLACK & STRIPE)", focused, cap: scaledCap(4_000))
        }

        // 8. Calendar Availability & Calendly when scheduling/calls come up
        if includeCalendarIfTriggered, let cal = loadCalendarAvailabilityIfNeeded(for: query, brain: brain) {
            appendSection("VERIFIED CALENDAR AVAILABILITY & CALENDLY", cal, cap: scaledCap(1_600))
        }

        // 9. Current focus & inbox snapshot
        if includeNowAndInbox {
            if let now = readFile(brain.appendingPathComponent("NOW.md")) {
                appendSection("NOW", now, cap: scaledCap(2_600))
            }
            if let inbox = readFile(brain.appendingPathComponent("INBOX.md")) {
                appendSection("INBOX", inbox, cap: scaledCap(1_600))
            }
        }

        return redactSecrets(sections.joined(separator: "\n\n"))
    }

    /// Compact style & learned-rules pack for draft rewriting (`regenerateDraft`) so rewritten emails
    /// and Slack replies strictly inherit Your Voice Guide, Taste Lab email/Slack picks, and Play Quiz decisions.
    package static func buildVoiceAndStyleContext(
        query: String = "",
        brainDirectory: URL? = nil,
        learningCacheURL: URL? = nil,
        maxTotalChars: Int = 11_000
    ) -> String {
        let brain = brainDirectory ?? BrainConfig.current.brainHome
        var sections: [String] = []
        var used = 0

        func add(_ heading: String, _ body: String, cap: Int) {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, used < maxTotalChars else { return }
            let eff = min(cap, maxTotalChars - used)
            guard eff > 120 else { return }
            let content = trimmed.count > eff ? String(trimmed.prefix(eff)) + "\n…[truncated]" : trimmed
            sections.append("### \(heading)\n\(content)")
            used += heading.count + content.count + 8
        }

        if let raw = readFile(brain.appendingPathComponent("memory/VOICE-GUIDE.md")) {
            add("VOICE GUIDE", raw, cap: 3_000)
        }
        if let raw = readFile(brain.appendingPathComponent("memory/design-and-voice-dna.md")) {
            let voiceOnly = extractMarkdownSections(
                from: raw,
                headingPrefixes: ["## Email Writing", "## Slack Communication", "## Content Writing"]
            )
            add("TASTE LAB EMAIL & SLACK PREFERENCES", voiceOnly.isEmpty ? compactTasteDNA(raw, maxChars: 2_800) : voiceOnly, cap: 2_800)
        }
        if let raw = loadLearnedPreferencesRaw(brain: brain, cacheOverride: learningCacheURL) {
            add("DIRECT DECISIONS (PLAY QUIZ)", compactLearnedPreferences(raw, maxChars: 2_800), cap: 2_800)
        }
        if let raw = readFile(brain.appendingPathComponent("memory/learned-from-conversations.md")) {
            add("LEARNED CONVERSATION & DRAFT RULES", compactConversationRules(raw, maxChars: 2_200), cap: 2_200)
        }
        let keywords = extractKeywords(from: query)
        if !keywords.isEmpty {
            let sent = loadMatchingSentEmails(brain: brain, keywords: keywords, limit: 2)
            if !sent.isEmpty {
                add("RECENT SENT EMAILS (VOICE REFERENCE)", sent, cap: 1_200)
            }
        }
        return redactSecrets(sections.joined(separator: "\n\n"))
    }

    private struct LearningCacheExtract: Decodable {
        let learnedPreferencesMarkdown: String?
        enum CodingKeys: String, CodingKey {
            case learnedPreferencesMarkdown = "learned_preferences_markdown"
        }
    }

    private static func loadLearnedPreferencesRaw(brain: URL, cacheOverride: URL? = nil) -> String? {
        if let raw = readFile(brain.appendingPathComponent("memory/LEARNED-PREFERENCES.md")),
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return raw
        }
        let cacheURL = cacheOverride ?? (
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        ).appendingPathComponent("TaskBoard/learning-cache.json")
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode(LearningCacheExtract.self, from: data),
              let md = decoded.learnedPreferencesMarkdown,
              !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return md
    }

    private static func stripLeadingBlurb(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        var out: [String] = []
        var started = false
        for line in lines {
            let s = line.trimmingCharacters(in: .whitespaces)
            if !started {
                if s.hasPrefix("## ") || s.hasPrefix("- ") || s.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil {
                    started = true
                } else {
                    continue
                }
            }
            if !s.isEmpty {
                out.append(line)
            }
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func compactLearnedPreferences(_ raw: String, maxChars: Int) -> String {
        let priorityHeadings = [
            "## Taught Rules",
            "## Answered Preferences",
            "## Explicit Rules & Corrections",
            "## Direct Decisions",
            "## Newly Synthesized Patterns",
            "## Recent Runtime Feedback",
            "## Recurring Quality Critic Lessons",
            "## Recent Approval & Discard Signals",
        ]
        var parts: [String] = []
        var used = 0
        for heading in priorityHeadings {
            let sec = extractMarkdownSections(from: raw, headingPrefixes: [heading])
            guard !sec.isEmpty else { continue }
            let block = sec.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
            if used + block.count + 2 > maxChars {
                let rem = maxChars - used - 20
                guard rem >= 180 else { break }
                parts.append(String(block.prefix(rem)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n…[truncated]")
                break
            }
            parts.append(block)
            used += block.count + 2
        }
        if !parts.isEmpty {
            return parts.joined(separator: "\n\n")
        }
        let cleaned = stripLeadingBlurb(raw)
        return cleaned.count > maxChars ? String(cleaned.prefix(maxChars)) : cleaned
    }

    private static func compactTasteDNA(_ raw: String, maxChars: Int) -> String {
        var groups: [(heading: String, bullets: [String])] = []
        var curHeading: String?
        var curBullets: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("## ") {
                if let h = curHeading, !curBullets.isEmpty {
                    groups.append((h, curBullets))
                }
                curHeading = s
                curBullets = []
            } else if s.hasPrefix("- "), let h = curHeading {
                if h.contains("Baseline Design Tokens") { continue }
                curBullets.append(s)
            }
        }
        if let h = curHeading, !curBullets.isEmpty {
            groups.append((h, curBullets))
        }
        guard !groups.isEmpty else {
            let cleaned = stripLeadingBlurb(raw)
            return cleaned.count > maxChars ? String(cleaned.prefix(maxChars)) : cleaned
        }

        func render(maxWhy: Int?) -> String {
            var out: [String] = []
            for g in groups {
                out.append(g.heading)
                for b in g.bullets {
                    if let maxWhy, let range = b.range(of: " | Your why: ") {
                        let main = String(b[..<range.lowerBound])
                        var why = String(b[range.upperBound...])
                        if why.count > maxWhy {
                            why = String(why.prefix(max(20, maxWhy - 4))).trimmingCharacters(in: .whitespaces) + "...\""
                        }
                        out.append("\(main) | Why: \(why)")
                    } else {
                        out.append(b)
                    }
                }
            }
            return out.joined(separator: "\n")
        }

        let full = render(maxWhy: nil)
        if full.count <= maxChars { return full }
        for limit in [180, 110, 65] {
            let candidate = render(maxWhy: limit)
            if candidate.count <= maxChars { return candidate }
        }
        let perGroup = max(240, maxChars / max(1, groups.count))
        let sliced = groups.map { g -> String in
            let blk = ([g.heading] + g.bullets).joined(separator: "\n")
            return blk.count > perGroup ? String(blk.prefix(perGroup)) : blk
        }.joined(separator: "\n")
        return sliced.count > maxChars ? String(sliced.prefix(maxChars)) : sliced
    }

    private static func compactConversationRules(_ raw: String, maxChars: Int) -> String {
        var groups: [(heading: String, bullets: [String])] = []
        var curHeading: String?
        var curBullets: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("## ") {
                if let h = curHeading, !curBullets.isEmpty {
                    groups.append((h, curBullets))
                }
                curHeading = s
                curBullets = []
            } else if s.hasPrefix("- "), curHeading != nil {
                curBullets.append(s)
            }
        }
        if let h = curHeading, !curBullets.isEmpty {
            groups.append((h, curBullets))
        }
        guard !groups.isEmpty else {
            let cleaned = stripLeadingBlurb(raw)
            return cleaned.count > maxChars ? String(cleaned.prefix(maxChars)) : cleaned
        }

        let dynamicPrefixes = ["## Learned from Chat", "## Learned from Draft Edits"]
        let top = groups.filter { g in dynamicPrefixes.contains { g.heading.hasPrefix($0) } }
        let rest = groups.filter { g in !dynamicPrefixes.contains { g.heading.hasPrefix($0) } }
        let ordered = top + rest

        let full = ordered.flatMap { [$0.heading] + $0.bullets }.joined(separator: "\n")
        if full.count <= maxChars { return full }
        let compact = ordered.flatMap { g -> [String] in
            let trimmed = g.bullets.map { b in
                b.replacingOccurrences(
                    of: #"\s*\((?:Alex (?:feedback|correction)[^)]*|Card chat \([^)]*)\)\s*$"#,
                    with: "",
                    options: .regularExpression
                ).trimmingCharacters(in: .whitespaces)
            }
            return [g.heading] + trimmed
        }.joined(separator: "\n")
        return compact.count > maxChars ? String(compact.prefix(maxChars)) : compact
    }

    /// Deterministic self-test verifying that ALL learned sources (Play Quiz, Taste Lab across all domains,
    /// Founder Lab, Conversation Learner, and latest Hard Rules) survive into BrainContextPack without truncation.
    package static func selfTestLearningInjection() -> [String] {
        var failures: [String] = []
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-ctx-selftest-\(UUID().uuidString)", isDirectory: true)
        let memDir = tmpRoot.appendingPathComponent("memory", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        do {
            try FileManager.default.createDirectory(at: memDir, withIntermediateDirectories: true)
            let hardRules = "# Hard Rules\n\n1. Drafts only.\n"
                + String(repeating: "2. Standard padding rule line for test.\n", count: 40)
                + "30. Only surface latest version per deliverable.\n"
            try hardRules.write(to: memDir.appendingPathComponent("hard-rules.md"), atomically: true, encoding: .utf8)

            let learnedPrefs = """
            # Learned Operating Preferences

            ## Taught Rules
            - **[Pricing & Proposals]** Default retainer pricing -> **$2,000/month, 3-month minimum**
            - **[Product & Prompts]** Default prompt split -> **5 branded + 5 navigational + 5 informational + 25 semantic**

            ## Distilled Curated Feedback Memories (40 indexed)
            """ + "\n" + String(repeating: "- **archive-mem**: Verbose historical archive item padding.\n", count: 60)
            try learnedPrefs.write(to: memDir.appendingPathComponent("LEARNED-PREFERENCES.md"), atomically: true, encoding: .utf8)

            let tasteDNA = """
            # Visual Design & Voice DNA

            ## Baseline Design Tokens
            """ + "\n" + String(repeating: "- Baseline design token line padding for truncation pressure.\n", count: 40) + """

            ## Visual UI & Surface Rules
            - **Card Surface**: Clean 10px card.

            ## Email Writing & Tone Rules
            - **Cold Outbound Style**: Never ask for a 15-minute demo next week because too much friction.

            ## Slack Communication Rules
            - **Client Slack Reply**: Leave a line of spacing between bullets and the opening line.
            """
            try tasteDNA.write(to: memDir.appendingPathComponent("design-and-voice-dna.md"), atomically: true, encoding: .utf8)

            let convRules = """
            # Learned Preferences from Conversations

            ## Deliverables
            """ + "\n" + String(repeating: "- Older seeded rule line padding for truncation pressure.\n", count: 45) + """

            ## Learned from Chat
            - Whenever creating a PR always open an engineering ticket in Notion.
            """
            try convRules.write(to: memDir.appendingPathComponent("learned-from-conversations.md"), atomically: true, encoding: .utf8)

            try "# Goals\n\n- **[Main Product]** Grow recurring revenue.\n"
                .write(to: memDir.appendingPathComponent("founder-goals.md"), atomically: true, encoding: .utf8)
            try "# Founder DNA\n\n## Prioritization & Autonomy Rules\n- Surface highest revenue leverage #1.\n"
                .write(to: memDir.appendingPathComponent("founder-thinking-dna.md"), atomically: true, encoding: .utf8)

            let pack28k = build(
                query: "proposal Slack PR",
                includeNowAndInbox: false,
                includeCalendarIfTriggered: false,
                maxTotalChars: 28_000,
                brainDirectory: tmpRoot
            )
            let required = [
                ("Hard Rule #30", "Only surface latest version per deliverable."),
                ("Play Quiz pricing", "$2,000/month, 3-month minimum"),
                ("Play Quiz prompt split", "5 branded + 5 navigational"),
                ("Taste Lab Email rule", "15-minute demo next week"),
                ("Taste Lab Slack rule", "Leave a line of spacing"),
                ("Learned from Chat rule", "Whenever creating a PR always open an engineering ticket"),
                ("Founder Goals", "Grow recurring revenue."),
                ("Founder Thinking DNA", "Surface highest revenue leverage #1."),
            ]
            for (label, needle) in required {
                if !pack28k.contains(needle) {
                    failures.append("BrainContextPack(28k) missed \(label): expected '\(needle)'")
                }
            }

            let voicePack = buildVoiceAndStyleContext(query: "proposal", brainDirectory: tmpRoot)
            if !voicePack.contains("15-minute demo next week") || !voicePack.contains("$2,000/month") {
                failures.append("BrainContextPack.buildVoiceAndStyleContext missed Taste Lab or Play Quiz voice rules")
            }
        } catch {
            failures.append("BrainContextPack.selfTestLearningInjection setup failed: \(error.localizedDescription)")
        }
        return failures
    }

    /// Tail-reads only the last `maxTailBytes` of `~/.taskboard/memory/activity.jsonl`
    /// so we never pull a 10+ MB log into RAM on every prompt.
    package static func loadMatchingRecentActivity(
        keywords: [String],
        maxTailBytes: UInt64 = 1_200_000,
        limit: Int = 8
    ) -> String {
        guard !keywords.isEmpty else { return "" }
        let url = BrainConfig.current.brainHome
            .appendingPathComponent("memory/activity.jsonl")
        guard let tailText = readTailUTF8(url: url, maxBytes: maxTailBytes) else { return "" }

        let lines = tailText.components(separatedBy: .newlines)
        let distinctiveKeywords = keywords.filter { $0.count >= 5 }
        var strongMatches: [(hits: Int, ts: String, line: String)] = []
        var singleMatches: [(hits: Int, ts: String, line: String)] = []

        for line in lines where !line.isEmpty {
            let low = line.lowercased()
            let hits = keywords.reduce(0) { acc, kw in acc + (low.contains(kw) ? 1 : 0) }
            let qualifiesStrong = hits >= 2 || (keywords.count == 1 && hits == 1)
            let qualifiesFallback = !qualifiesStrong && hits == 1 && distinctiveKeywords.contains(where: { low.contains($0) })
            guard qualifiesStrong || qualifiesFallback else { continue }

            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let ts = String(((obj["ts"] as? String) ?? "").prefix(10))
            let source = (obj["source"] as? String) ?? ""
            let actor = (obj["actor"] as? String) ?? ""
            let text = ((obj["text"] as? String) ?? "").replacingOccurrences(of: "\n", with: " ")
            let items = (obj["action_items"] as? [String]) ?? []
            var snippet = "- [\(ts) \(source) \(actor)] \(String(text.prefix(320)))"
            if !items.isEmpty {
                snippet += " | Action items: " + items.prefix(5).joined(separator: "; ")
            }
            if qualifiesStrong {
                strongMatches.append((hits, ts, snippet))
            } else if singleMatches.count < 40 {
                singleMatches.append((hits, ts, snippet))
            }
        }

        var chosen = strongMatches
        if chosen.count < 3 {
            chosen.append(contentsOf: singleMatches)
        }
        chosen.sort { lhs, rhs in
            if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
            return lhs.ts > rhs.ts
        }
        let top = chosen.prefix(limit).map(\.line)
        return top.isEmpty ? "" : "### Matching Past Calls, Sessions & Feeds\n" + top.joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func readFile(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private static func readTailUTF8(url: URL, maxBytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let endOffset = try? handle.seekToEnd() else { return nil }
        let startOffset = endOffset > maxBytes ? endOffset - maxBytes : 0
        do {
            try handle.seek(toOffset: startOffset)
            let data = try handle.readToEnd() ?? Data()
            var text = String(decoding: data, as: UTF8.self)
            if startOffset > 0, let firstNL = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNL)...])
            }
            return text
        } catch {
            return nil
        }
    }

    private static func extractMarkdownSections(from markdown: String, headingPrefixes: [String]) -> String {
        let lines = markdown.components(separatedBy: .newlines)
        var captured: [String] = []
        var insideWanted = false
        for line in lines {
            if line.hasPrefix("## ") {
                insideWanted = headingPrefixes.contains { line.hasPrefix($0) }
            }
            if insideWanted {
                captured.append(line)
            }
        }
        return captured.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildFocusedBusinessMap(raw: String, keywords: [String], maxChars: Int) -> String {
        let coreSections = extractMarkdownSections(
            from: raw,
            headingPrefixes: ["## Company", "## Business Line", "## Product", "## Slack Workspace", "## Agent"]
        )
        let expandedKeywords = keywords
        var matchedBlocks: [String] = []
        if !expandedKeywords.isEmpty {
            var currentHeading = ""
            let lines = raw.components(separatedBy: .newlines)
            var idx = 0
            while idx < lines.count {
                let line = lines[idx]
                if line.hasPrefix("## ") {
                    currentHeading = line
                    idx += 1
                    continue
                }
                if line.hasPrefix("- ") {
                    var block = [line]
                    var nextIdx = idx + 1
                    while nextIdx < lines.count && (lines[nextIdx].hasPrefix("  ") || lines[nextIdx].hasPrefix("\t")) {
                        if !lines[nextIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                            block.append(lines[nextIdx])
                        }
                        nextIdx += 1
                    }
                    let combined = block.joined(separator: "\n")
                    let low = combined.lowercased()
                    if expandedKeywords.contains(where: { low.contains($0) }) {
                        let prefix = currentHeading.isEmpty ? "" : "[\(currentHeading.dropFirst(3))] "
                        matchedBlocks.append("\(prefix)\(combined)")
                        if matchedBlocks.count >= 24 { break }
                    }
                    idx = nextIdx
                    continue
                }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, expandedKeywords.contains(where: { trimmed.lowercased().contains($0) }) {
                    let prefix = currentHeading.isEmpty ? "" : "[\(currentHeading.dropFirst(3))] "
                    matchedBlocks.append("\(prefix)\(trimmed)")
                    if matchedBlocks.count >= 24 { break }
                }
                idx += 1
            }
        }
        var parts: [String] = []
        if !matchedBlocks.isEmpty {
            parts.append("Matched entities (full blocks with protection rules):\n" + matchedBlocks.joined(separator: "\n"))
        }
        if !coreSections.isEmpty {
            parts.append(coreSections)
        }
        let joined = parts.joined(separator: "\n\n")
        if joined.count <= maxChars { return joined }
        return String(joined.prefix(maxChars)) + "\n…[truncated]"
    }

    private struct CachedContactPayload: Decodable {
        struct Entry: Decodable {
            let email: String
            let name: String
            let sentCount: Int?
            let receivedCount: Int?
        }
        let contacts: [Entry]?
    }

    private static func loadMatchingContacts(keywords: [String], limit: Int) -> String {
        guard !keywords.isEmpty else { return "" }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskBoard/contacts-cache.json")
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachedContactPayload.self, from: data),
              let contacts = payload.contacts else {
            return ""
        }
        var scored: [(score: Int, line: String)] = []
        for entry in contacts {
            let haystack = "\(entry.name) \(entry.email)".lowercased()
            let hits = keywords.reduce(0) { acc, kw in acc + (haystack.contains(kw) ? 1 : 0) }
            guard hits >= 1 else { continue }
            let sent = entry.sentCount ?? 0
            let recv = entry.receivedCount ?? 0
            let score = hits * 100 + min(sent, 25) * 3 + min(recv, 25)
            let label = entry.name.isEmpty ? entry.email : "\(entry.name) <\(entry.email)>"
            scored.append((score, "- \(label) (sent: \(sent), received: \(recv))"))
        }
        scored.sort { $0.score > $1.score }
        return scored.prefix(limit).map(\.line).joined(separator: "\n")
    }

    private static func loadMatchingSentEmails(brain: URL, keywords: [String], limit: Int) -> String {
        let evidenceDir = brain.appendingPathComponent("evidence")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: evidenceDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return ""
        }
        let sentFiles = files
            .filter { $0.lastPathComponent.hasPrefix("email-sent-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let newest = sentFiles.last,
              let content = try? String(contentsOf: newest, encoding: .utf8) else {
            return ""
        }

        struct EmailSample {
            let hits: Int
            let ts: String
            let to: String
            let subject: String
            let body: String
        }

        var matched: [EmailSample] = []
        var recentConcise: [EmailSample] = []

        for line in content.components(separatedBy: .newlines) where !line.isEmpty {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let rawBody = ((obj["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawBody.isEmpty else { continue }
            let to = ((obj["to"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let subject = ((obj["subject"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ts = String(((obj["ts"] as? String) ?? "").prefix(10))
            let hay = "\(to) \(subject) \(rawBody)".lowercased()
            let hits = keywords.reduce(0) { acc, kw in acc + (hay.contains(kw) ? 1 : 0) }
            let clippedBody = rawBody.count > 340 ? String(rawBody.prefix(340)) + "…" : rawBody
            let sample = EmailSample(hits: hits, ts: ts, to: to, subject: subject, body: clippedBody)

            if hits >= 1 {
                matched.append(sample)
            } else if rawBody.count >= 40 && rawBody.count <= 450 {
                recentConcise.append(sample)
            }
        }

        matched.sort { lhs, rhs in
            if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
            return lhs.ts > rhs.ts
        }
        recentConcise.sort { $0.ts > $1.ts }

        var chosen = Array(matched.prefix(limit))
        if chosen.count < min(2, limit) {
            let need = min(2, limit) - chosen.count
            chosen.append(contentsOf: recentConcise.prefix(need))
        }
        return chosen.map { sample in
            let header = "[\(sample.ts)] To: \(sample.to) | Subject: \(sample.subject)"
            return "\(header)\n\(sample.body)"
        }.joined(separator: "\n---\n")
    }

    private static func loadCalendarAvailabilityIfNeeded(for prompt: String, brain: URL) -> String? {
        guard shouldLoadCalendar(for: prompt) else { return nil }
        let script = brain.appendingPathComponent("lib/taskboard_brain/calendar_avail.py").path
        guard FileManager.default.fileExists(atPath: script) else { return nil }
        let fallback = ""

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [script]
        let outPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            return fallback
        }

        let outBox = OSAllocatedUnfairLock(initialState: Data())
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.withLock { $0 = d }
            group.leave()
        }

        if done.wait(timeout: .now() + 8.0) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return fallback
        }
        _ = group.wait(timeout: .now() + 1.0)
        let txt = String(data: outBox.withLock { $0 }, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return txt.isEmpty ? fallback : txt
    }
}
#endif
