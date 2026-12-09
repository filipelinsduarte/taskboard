#if os(macOS)
import Foundation
import os
import Shared

/// Display-side plain-language and Unicode emoji sanitizer for TaskBoard v2.
/// Applied to brain-supplied text shown in the UI (summaries, flags, step statuses,
/// assignment reasons, Chief replies, conversation messages, and errors).
/// Never applied to client-facing email or Slack draft bodies.
enum V2PlainText {
    // MARK: - Emoji Shortcode Map

    static let shortcodes: [String: String] = [
        ":white_check_mark:": "✅",
        ":heavy_check_mark:": "✔️",
        ":check:": "✅",
        ":x:": "❌",
        ":cross_mark:": "❌",
        ":warning:": "⚠️",
        ":question:": "❓",
        ":grey_question:": "❔",
        ":hourglass:": "⏳",
        ":hourglass_flowing_sand:": "⏳",
        ":clock:": "⏰",
        ":alarm_clock:": "⏰",
        ":robot:": "🤖",
        ":robot_face:": "🤖",
        ":envelope:": "✉️",
        ":email:": "✉️",
        ":e-mail:": "✉️",
        ":speech_balloon:": "💬",
        ":slack:": "💬",
        ":memo:": "📝",
        ":pencil:": "✏️",
        ":pencil2:": "✏️",
        ":rocket:": "🚀",
        ":fire:": "🔥",
        ":sparkles:": "✨",
        ":bulb:": "💡",
        ":lightbulb:": "💡",
        ":calendar:": "📅",
        ":date:": "📅",
        ":bell:": "🔔",
        ":thumbsup:": "👍",
        ":+1:": "👍",
        ":thumbsdown:": "👎",
        ":-1:": "👎",
        ":tada:": "🎉",
        ":eyes:": "👀",
        ":mag:": "🔍",
        ":wrench:": "🔧",
        ":hammer_and_wrench:": "🛠️",
        ":credit_card:": "💳",
        ":moneybag:": "💰",
        ":red_circle:": "🔴",
        ":orange_circle:": "🟠",
        ":large_orange_circle:": "🟠",
        ":yellow_circle:": "🟡",
        ":large_yellow_circle:": "🟡",
        ":green_circle:": "🟢",
        ":large_green_circle:": "🟢",
        ":blue_circle:": "🔵",
        ":large_blue_circle:": "🔵",
        ":pause_button:": "⏸️",
        ":stop_sign:": "🛑",
        ":zap:": "⚡",
        ":pushpin:": "📌",
        ":pin:": "📌",
        ":link:": "🔗",
        ":inbox_tray:": "📥",
        ":outbox_tray:": "📤",
        ":wave:": "👋",
        ":pray:": "🙏",
        ":slightly_smiling_face:": "🙂",
        ":smile:": "😄",
        ":blush:": "😊",
        ":100:": "💯",
        ":checkered_flag:": "🏁",
        ":triangular_flag_on_post:": "🚩",
        ":flag:": "🚩",
        ":no_entry:": "⛔",
        ":no_entry_sign:": "🚫",
        ":rotating_light:": "🚨",
        ":chart_with_upwards_trend:": "📈",
        ":chart_with_downwards_trend:": "📉"
    ]

    // MARK: - Compiled Regexes

    private static let swiftUnicodeEscapeRegex = #/\\+u\{([0-9A-Fa-f]{1,8})\}/#
    private static let surrogatePairEscapeRegex = #/\\+u([Dd][89AaBb][0-9A-Fa-f]{2})\\+u([Dd][CcDdEeFf][0-9A-Fa-f]{2})/#
    private static let bmpUnicodeEscapeRegex = #/\\+u([0-9A-Fa-f]{4})/#
    private static let shortcodeRegex = #/:([a-z0-9_+-]{1,32}):/#

    private static let assignedWithParensRegex = #/(?i)\bassigned\s+to\s*:?\s*([^(\n]+?)\s*\(([^)]+)\)/#
    private static let assignedViaRegex = #/(?i)\bassigned\s+to\s*:?\s*([^\n(]+?)\s+via\s+([A-Za-z0-9._ -]+)/#
    private static let dispatchedLineRegex = #/(?i)\bdispatched\s*:?\s*([0-9]{1,2}:[0-9]{2}(?:\s*[A-Za-z]+)?)\s+to\s+([^\s,(]+(?:\s+[^\s,(]+)?)\s+via\s+([^\s,;()]+)/#
    private static let dispatchedAtRegex = #/(?i)\bdispatched\s*:?\s*([^\s,;]+)\s+at\s+([^\n,;()]+)/#
    private static let cardStatusPrefixRegex = #/(?i)\bcard\s+card-[0-9a-f]{6,}\s*:/#
    private static let cardIDRegex = #/(?i)\bcard-[0-9a-f]{6,}\b/#
    private static let uuidRegex = #/\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b/#
    private static let hex32Regex = #/\b[0-9a-fA-F]{32}\b/#
    private static let slackChannelIDInParensRegex = #/\s*\(([CDGUW][A-Z0-9]{8,})\)/#
    private static let rawPrefixedIDRegex = #/(?i)\b(?:run|sess|session|req|msg|evt|job|task|q)-[0-9a-zA-Z_-]{4,}\b/#
    private static let sessionStampIDRegex = #/\bs-\d{8}-\d{6}-[0-9a-fA-F]{4,}\b/#
    private static let keyValueDebugRegex = #/(?i)\b(?:task_type|privacy|engine|route|router|mode|host|tty|pid|session_id|session|page_id|run_id|card_id|question_id|thread_ts|thread_id|channel_id|score|confidence|source|kind|status|model|agent_id|workspace_id|team_id|user_id|reason)\s*=\s*(?:"[^"]*"|'[^']*'|[^\s,;)\]]+)/#
    private static let keywordTagRegex = #/(?i)\b(?:matched\s+)?(?:reason\s*:\s*)?keyword\s*:\s*[^\s,;)\]]+/#
    private static let jsonlPathRegex = #/(?i)(?:~|\/)?[^\s,;()]*\.jsonl\b/#
    private static let localScriptPathRegex = #/(?:~|\/Users\/[^\s,;()]+|\/workspace\/[^\s,;()]+)\/[^\s,;()"'`<>]+/#
    private static let relativeAssetPathRegex = #/\b(?:preview|research|assets|sessions|context)\/[A-Za-z0-9._\/-]+\.(?:html|css|svg|mjs|js|md|json|png|jpg|webp|txt|py|sh)\b/#
    private static let cliBacktickCommandRegex = #/`(?:node|python3?|bash|sh|zsh|brain|gws|open|curl|rsync|git|npm|npx|swift)\b[^`]*`/#
    private static let exitCodeParenRegex = #/(?i)\(\s*open\s+-a\b[^)]*\)/#
    private static let testTimingParenRegex = #/(?i)\(\s*\d+\s+failed\s*,\s*\d+(?:\.\d+)?\s*(?:ms|s)\s*\)/#
    private static let nodeModuleErrorClauseRegex = #/(?i)(?:running\s+)?directly\s+under\s+Node\.js\s+v?[0-9.]+\s+errors?\s+with\s+MODULE_NOT_FOUND\s+because\s+Node\s+[0-9.]+\s+expects[^.,;\n]*,\s*(?:while\s+)?/#
    private static let routeMetaHeaderRegex = #/(?im)^\s*(?:Route|Question-ID|Session|Page-ID|Run-ID)\s*:\s*.*$/#
    private static let urlOrEmailProtectRegex = #/(?:https?:\/\/[^\s)\]]+|slack:\/\/[^\s)\]]+|[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})/#
    private static let genericSnakeCaseRegex = #/\b([a-z][a-z0-9]*(?:_[a-z0-9]+)+)\b/#

    private static let agentWorkingRegex = try! NSRegularExpression(pattern: #"(?i)\bagent_working\b"#)

    private static let compiledKnownReplacements: [(regex: NSRegularExpression, replacement: String)] = [
        (#"(?i)\bneeds_your_answer\b"#, "Needs your answer"),
        (#"(?i)\bneeds_answer\b"#, "Needs your answer"),
        (#"(?i)\bwaiting_on_others\b"#, "Waiting on a reply"),
        (#"(?i)\bnot_picked_up_yet\b"#, "Not started yet"),
        (#"(?i)\bnot_picked_up\b"#, "Not started yet"),
        (#"(?i)\bneeds_me\b"#, "Needs you"),
        (#"(?i)\bin_progress\b"#, "In progress"),
        (#"(?i)\bapprove_agent_plan\b"#, "agent task"),
        (#"(?i)\bsend_email\b"#, "send email"),
        (#"(?i)\bsend_slack\b"#, "send Slack message"),
        (#"(?i)\bstripe_action\b"#, "billing update"),
        (#"(?i)\breply_draft_only\b"#, "draft only"),
        (#"(?i)\bagent_question\b"#, "question"),
        (#"(?i)\bmark_done\b"#, "finish task"),
        (#"(?i)\bdraft_ready\b"#, "draft ready"),
        (#"(?i)\brevision_requested\b"#, "changes requested"),
        (#"(?i)\bmissing_scope\b"#, "missing permission"),
        (#"(?i)\binvalid_auth\b"#, "connection expired"),
        (#"(?i)\bchat:write\b"#, "message sending"),
        (#"(?i)\b.taskboard\b"#, "Brain"),
        (#"(?i)\bbrain_agent\b"#, "TaskBoard Brain"),
        (#"(?i)\bclaude_code\b"#, "Claude Code"),
        (#"(?i)\bretry\s+hand-?off\b"#, "Ask again"),
        (#"(?i)\bwaiting\s+for\s+pick-?up\b"#, "waiting for an agent"),
        (#"(?i)\bnot\s+picked\s+up\s+yet\b"#, "Not started yet"),
        (#"(?i)\bpicked\s+up\b"#, "started"),
        (#"(?i)\bno\s+ack\b"#, "no reply yet"),
        (#"(?i)\brouter\s+reasons?\s*:?"#, ""),
        (#"(?i)\brouter\s*:"#, ""),
        (#"(?i)\breason\s*:\s*(?=[,;)\]]|$)"#, ""),
        (#"(?i)\btask_type\b"#, ""),
        (#"(?i)\bprivacy\s*:"#, ""),
        (#"(?i)\bkeyword\s*:"#, ""),
        (#"(?i)\bhand-?offs?\b"#, "request"),
        (#"(?i)\bpick-?ups?\b"#, "start"),
        (#"(?i)\back(?:ed)?\b"#, "confirmation"),
        (#"(?i)\bstalled\b"#, "Not started yet"),
        (#"(?i)\bqueued\b"#, "Waiting for an agent"),
        (#"(?i)\brouter\b"#, "assistant"),
        (#"(?i)\brouting\b"#, "sending"),
        (#"(?i)\bdispatched\b"#, "sent"),
        (#"(?i)\bengines?\b"#, "AI"),
        (#"(?i)\bjsonl\b"#, ""),
        (#"(?i)\blaunchd\b"#, "background service"),
        (#"(?i)\bwebhooks?\b"#, "Slack notification"),
        (#"(?i)\bsession\s+ids?\b"#, "session"),
        (#"(?i)\bpage\s+ids?\b"#, "task"),
        (#"(?i)\braw\s+ids?\b"#, "reference"),
        (#"(?i)\btriaging\b"#, "sorting"),
        (#"(?i)\btriaged\b"#, "sorted"),
        (#"(?i)\bHTTP\s+[45]\d\d\b"#, "a temporary error"),
        (#"(?i)\bMODULE_NOT_FOUND\b"#, ""),
        (#"(?i)\bNode\.js\s+v?[0-9.]+\b"#, ""),
        (#"(?i)\bexited\s+with\s+code\s+\d+\b"#, ""),
        (#"(?i)\(card\s+another\s+task\s*(?:,\s*)?\)"#, ""),
        (#"(?i)\(card\s+another\s+task,\s*or\s+Send\s+email\s+in\s+TaskBoard\)"#, ""),
        (#"(?i)\(OSStatus\s*-?\d+\)"#, ""),
        (#"(?i)\bOSStatus\s*-?\d+\b"#, "")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static let compiledPunctuationCleanups: [(regex: NSRegularExpression, replacement: String)] = [
        (#"\(\s*[,;:|·\-–—]*\s*\)"#, ""),
        (#"\[\s*[,;:|·\-–—]*\s*\]"#, ""),
        (#"\(\s*(?:reason\s*:?|via|with|from)\s*[,;]*\s*\)"#, ""),
        (#"\(\s*[,;:|·]+\s*"#, "("),
        (#"\s*[,;:|·]+\s*\)"#, ")"),
        (#"\s+\|\s+"#, " · "),
        (#",\s*,+"#, ","),
        (#";\s*;+"#, ";"),
        (#"\s+([,.;:?!])"#, "$1"),
        (#"[ \t]{2,}"#, " ")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    private static let emptyParensRegex = try! NSRegularExpression(pattern: #"\(\s*\)"#)

    private struct HumanizeCacheKey: Hashable {
        let raw: String
        let agentName: String
    }

    private static let humanizeCache = OSAllocatedUnfairLock(initialState: [HumanizeCacheKey: String]())
    private static let maxHumanizeCacheEntries = 1024

    private static func replaceMatches(in text: String, regex: NSRegularExpression, template: String) -> String {
        let nsRange = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: nsRange, withTemplate: template)
    }

    // MARK: - Public API

    /// Decodes `\uXXXX` (including surrogate pairs), `\u{...}` escapes, and `:shortcodes:` into real UTF-8 Unicode,
    /// and strips replacement characters (`\u{FFFD}`) and stray control characters.
    static func decodeEmojiAndEscapes(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw

        // 1. Swift-style \u{1F44D}
        if text.contains("\\u{") {
            for match in text.matches(of: swiftUnicodeEscapeRegex).reversed() {
                if let value = UInt32(match.1, radix: 16), let scalar = UnicodeScalar(value) {
                    text.replaceSubrange(match.range, with: String(scalar))
                }
            }
        }

        // 2. JSON UTF-16 surrogate pairs \uD83D\uDE80
        if text.contains("\\u") || text.contains("\\U") {
            for match in text.matches(of: surrogatePairEscapeRegex).reversed() {
                if let high = UInt32(match.1, radix: 16),
                   let low = UInt32(match.2, radix: 16) {
                    let codePoint = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
                    if let scalar = UnicodeScalar(codePoint) {
                        text.replaceSubrange(match.range, with: String(scalar))
                    }
                }
            }

            // 3. Single BMP \uXXXX
            for match in text.matches(of: bmpUnicodeEscapeRegex).reversed() {
                if let value = UInt32(match.1, radix: 16),
                   !(0xD800...0xDFFF).contains(value),
                   let scalar = UnicodeScalar(value) {
                    text.replaceSubrange(match.range, with: String(scalar))
                }
            }
        }

        // 4. :shortcode: -> Unicode emoji
        if text.contains(":") {
            for match in text.matches(of: shortcodeRegex).reversed() {
                let key = String(match.0).lowercased()
                if let emoji = shortcodes[key] {
                    text.replaceSubrange(match.range, with: emoji)
                }
            }
        }

        // 5. Remove replacement characters (tofu / U+FFFD) and stray control characters
        if text.contains("\u{FFFD}") || text.unicodeScalars.contains(where: { isUnsafeControlScalar($0) }) {
            text = String(text.unicodeScalars.filter { $0.value != 0xFFFD && !isUnsafeControlScalar($0) })
        }

        return text
    }

    /// Friendly display name for an agent (never raw repo/CLI names or snake_case).
    static func friendlyAgentName(_ raw: String) -> String {
        let cleaned = decodeEmojiAndEscapes(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Your agent" }
        let lower = cleaned.lowercased()
        switch lower {
        case ".taskboard", "taskboard_brain", "brain":
            return "Brain"
        case "brain_agent", "brain-agent", "brainagent", "taskboard brain":
            return "TaskBoard Brain"
        case "claude_code", "claude-code", "claude code":
            return "Claude Code"
        case "chief", "chief_of_staff", "chief-of-staff":
            return "Chief of Staff"
        case "agent":
            return "Your agent"
        default:
            if cleaned.contains("_") {
                return cleaned
                    .split(separator: "_")
                    .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    .joined(separator: " ")
            }
            return cleaned
        }
    }

    /// Friendly display name for an AI model/engine.
    static func friendlyEngineName(_ raw: String) -> String {
        let trimmed = decodeEmojiAndEscapes(raw)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'.,;)")))
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower == "claude" || lower.hasPrefix("claude_") || lower.hasPrefix("claude-") {
            if lower.contains("opus") { return "Claude Opus" }
            if lower.contains("sonnet") { return "Claude Sonnet" }
            if lower.contains("haiku") { return "Claude Haiku" }
            return "Claude"
        }
        if lower == "codex" || lower.hasPrefix("codex_") || lower.hasPrefix("codex-") {
            return "Codex"
        }
        if lower == "gemini" || lower.hasPrefix("gemini_") || lower.hasPrefix("gemini-") {
            return "Gemini"
        }
        if lower == "grok" || lower.hasPrefix("grok_") || lower.hasPrefix("grok-") {
            return "Grok"
        }
        if lower.contains("ollama") || lower == "local" || lower == "ollama" {
            return "Local AI"
        }
        if trimmed.contains("_") {
            return trimmed
                .split(separator: "_")
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
        }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    /// Formats an agent + optional AI engine assignment in plain language, e.g.
    /// `"Partnerships Agent is on it (using Claude)"`.
    static func humanizeAssignment(agent: String, engine: String?, compact: Bool = false) -> String {
        let baseAgent = friendlyAgentName(agent)
        let displayAgent = ensureRoleAgentSuffixIfNeeded(baseAgent)
        let displayEngine = engine.map(friendlyEngineName) ?? ""

        if compact {
            if !displayEngine.isEmpty {
                return "\(displayAgent) (using \(displayEngine))"
            }
            return displayAgent
        }

        if !displayEngine.isEmpty {
            return "\(displayAgent) is on it (using \(displayEngine))"
        }
        return "\(displayAgent) is on it"
    }

    /// Maps internal decision badges to friendly founder-facing pill labels.
    static func friendlyDecisionBadge(_ raw: String) -> String {
        let cleaned = humanize(raw)
        let lower = cleaned.lowercased()
        if lower.contains("already sent") || lower == "sent" {
            return "✅ Sent"
        }
        if lower.contains("approved") || lower == "send" {
            return "✅ Approved"
        }
        if lower.contains("discard") {
            return "Discarded"
        }
        if lower.contains("revise") || lower.contains("revision") {
            return "✏️ Asked for changes"
        }
        if lower.contains("answer") {
            return "💬 Answered"
        }
        return cleaned.isEmpty ? "Updated" : cleaned
    }

    /// Converts an error into a plain, jargon-free message.
    static func friendlyError(_ error: Error) -> String {
        let raw = error.localizedDescription
        let humanized = humanize(raw)
        return humanized.isEmpty ? "Something went wrong. Please try again." : humanized
    }

    private static let markdownHumanizeCache = OSAllocatedUnfairLock(initialState: [HumanizeCacheKey: String]())
    private static let multiSpaceRegex = try! NSRegularExpression(pattern: "  +", options: [])

    /// Strict URL allowlist for clickable links parsed from Markdown or card text.
    static func isSafeWebOrMailURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "mailto" {
            return !(url.absoluteString.dropFirst("mailto:".count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        guard scheme == "https" || scheme == "http" else { return false }
        guard url.user == nil, url.password == nil else { return false }
        guard let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// App-wide `openURL` defense-in-depth allowlist (adds `slack://` for Slack deep links).
    static func isAllowedAppURL(_ url: URL) -> Bool {
        if isSafeWebOrMailURL(url) { return true }
        guard let scheme = url.scheme?.lowercased(), scheme == "slack" else { return false }
        let host = url.host?.lowercased() ?? ""
        return host == "open" || host == "channel" || host == "user"
    }

    /// Builds a Markdown `AttributedString` while preserving UTF-8 emojis, humanizing jargon,
    /// and stripping any non-allowlisted URL schemes (such as `file://`, `smb://`, `applescript://`).
    static func markdownAttributed(_ raw: String, agentName: String? = nil) -> AttributedString {
        let clean = humanizePreservingMarkdown(raw, agentName: agentName)
        if var parsed = try? AttributedString(markdown: clean, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            for run in parsed.runs {
                if let link = run.link, !isSafeWebOrMailURL(link) {
                    parsed[run.range].link = nil
                }
            }
            return parsed
        }
        return AttributedString(clean.replacingOccurrences(of: "**", with: ""))
    }

    /// Plain-language sanitizer for Markdown-bearing text (tables, bold, headings, inline links, bullets).
    /// Strips internal IDs, local file paths, CLI commands, and snake_case jargon WITHOUT destroying
    /// Markdown pipes (`|`), bold (`**`), headings (`#`), or site paths (`/blog/...`).
    static func humanizePreservingMarkdown(_ raw: String, agentName: String? = nil) -> String {
        guard !raw.isEmpty else { return "" }
        let cacheKey: HumanizeCacheKey? = raw.utf8.count <= 4096
            ? HumanizeCacheKey(raw: raw, agentName: agentName ?? "")
            : nil
        if let cacheKey, let cached = markdownHumanizeCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        let friendlyAgent = agentName.map(friendlyAgentName)

        var text = decodeEmojiAndEscapes(raw)

        // Protect URLs, emails, and inline code spans (e.g. `/ai-models/perplexity-tracker`)
        var protectedTokens: [(placeholder: String, original: String)] = []
        let inlineCodeRegex = #/`[^`\n]+`/#
        for match in text.matches(of: inlineCodeRegex).reversed() {
            let original = String(match.0)
            // Still drop CLI command snippets like `node --test ...`
            if original.wholeMatch(of: cliBacktickCommandRegex) != nil { continue }
            let token = "\u{E000}C\(protectedTokens.count)\u{E001}"
            protectedTokens.append((token, original))
            text.replaceSubrange(match.range, with: token)
        }
        for match in text.matches(of: urlOrEmailProtectRegex).reversed() {
            let original = String(match.0)
            if original.lowercased().hasSuffix(".jsonl") { continue }
            let token = "\u{E000}U\(protectedTokens.count)\u{E001}"
            protectedTokens.append((token, original))
            text.replaceSubrange(match.range, with: token)
        }

        // Strip internal debug metadata, local paths, raw IDs, and snake_case jargon
        text = text.replacing(routeMetaHeaderRegex, with: "")
        text = text.replacing(nodeModuleErrorClauseRegex, with: "")
        text = text.replacing(exitCodeParenRegex, with: "")
        text = text.replacing(testTimingParenRegex, with: "")
        text = text.replacing(cliBacktickCommandRegex, with: "")
        text = text.replacing(jsonlPathRegex, with: "")
        text = text.replacing(localScriptPathRegex, with: "")
        text = text.replacing(relativeAssetPathRegex, with: "")
        text = text.replacing(sessionStampIDRegex, with: "")
        text = text.replacing(keywordTagRegex, with: "")
        text = text.replacing(keyValueDebugRegex, with: "")
        text = text.replacing(cardStatusPrefixRegex, with: "Related task:")
        text = text.replacing(cardIDRegex, with: "another task")
        text = text.replacing(uuidRegex, with: "")
        text = text.replacing(hex32Regex, with: "")
        text = text.replacing(slackChannelIDInParensRegex, with: "")
        text = text.replacing(rawPrefixedIDRegex, with: "")

        let workingReplacement = NSRegularExpression.escapedTemplate(
            for: friendlyAgent.map { "\($0) is on it" } ?? "Agent is on it"
        )
        text = replaceMatches(in: text, regex: agentWorkingRegex, template: workingReplacement)
        for entry in compiledKnownReplacements {
            text = replaceMatches(in: text, regex: entry.regex, template: entry.replacement)
        }

        for match in text.matches(of: genericSnakeCaseRegex).reversed() {
            let word = String(match.1)
            let spaced = word.replacingOccurrences(of: "_", with: " ")
            text.replaceSubrange(match.range, with: spaced)
        }

        // Light whitespace cleanup without replacing Markdown ` | ` pipes
        text = replaceMatches(in: text, regex: emptyParensRegex, template: "")
        text = replaceMatches(in: text, regex: multiSpaceRegex, template: " ")

        for (placeholder, original) in protectedTokens {
            text = text.replacingOccurrences(of: placeholder, with: original)
        }

        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cacheKey {
            markdownHumanizeCache.withLock { cache in
                if cache.count >= 512 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[cacheKey] = result
            }
        }
        return result
    }

    /// Main display-side sanitizer applied to ALL brain-supplied text shown in the UI.
    /// Maps jargon to plain words, strips `key=value` debug fragments, raw IDs/UUIDs, `jsonl`,
    /// converts `snake_case` statuses, and ensures Unicode emojis render cleanly.
    static func humanize(_ raw: String, agentName: String? = nil) -> String {
        guard !raw.isEmpty else { return "" }
        let cacheKey: HumanizeCacheKey? = raw.utf8.count <= 2048
            ? HumanizeCacheKey(raw: raw, agentName: agentName ?? "")
            : nil
        if let cacheKey, let cached = humanizeCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        let friendlyAgent = agentName.map(friendlyAgentName)

        // Step 1: Decode \u escapes, :shortcodes:, and strip U+FFFD
        var text = decodeEmojiAndEscapes(raw)

        // Step 2: Protect URLs and email addresses from token rewrites
        var protectedTokens: [(placeholder: String, original: String)] = []
        for match in text.matches(of: urlOrEmailProtectRegex).reversed() {
            let original = String(match.0)
            // Drop local file paths ending in .jsonl even if somehow matched
            if original.lowercased().hasSuffix(".jsonl") { continue }
            let token = "\u{E000}\(protectedTokens.count)\u{E001}"
            protectedTokens.append((token, original))
            text.replaceSubrange(match.range, with: token)
        }

        // Step 3: Rewrite "Assigned to <Agent> (engine=..., reason: ...)" and "Assigned to: <Agent> via <Engine>"
        for match in text.matches(of: assignedWithParensRegex).reversed() {
            let rawAgent = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let insideParens = String(match.2)
            let engineMatch = insideParens.firstMatch(of: #/(?i)\bengine\s*=\s*([A-Za-z0-9._-]+)/#)
            let engineVal = engineMatch.map { String($0.1) }
            let replacement = humanizeAssignment(agent: rawAgent, engine: engineVal)
            text.replaceSubrange(match.range, with: replacement)
        }
        for match in text.matches(of: assignedViaRegex).reversed() {
            let rawAgent = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawEngine = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = humanizeAssignment(agent: rawAgent, engine: rawEngine)
            text.replaceSubrange(match.range, with: replacement)
        }

        // Step 4: Rewrite "Dispatched: 11:06 to .taskboard via brain-host"
        for match in text.matches(of: dispatchedLineRegex).reversed() {
            let time = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            let target = friendlyAgentName(String(match.2))
            text.replaceSubrange(match.range, with: "Sent to \(target) at \(time)")
        }
        for match in text.matches(of: dispatchedAtRegex).reversed() {
            let target = friendlyAgentName(String(match.1))
            let time = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            text.replaceSubrange(match.range, with: "Sent to \(target) (\(time))")
        }

        // Step 5: Strip internal metadata lines, file paths, CLI/test jargon, debug key=value, keyword:, raw IDs, UUIDs
        text = text.replacing(routeMetaHeaderRegex, with: "")
        text = text.replacing(nodeModuleErrorClauseRegex, with: "")
        text = text.replacing(exitCodeParenRegex, with: "")
        text = text.replacing(testTimingParenRegex, with: "")
        text = text.replacing(cliBacktickCommandRegex, with: "")
        text = text.replacing(jsonlPathRegex, with: "")
        text = text.replacing(localScriptPathRegex, with: "")
        text = text.replacing(relativeAssetPathRegex, with: "")
        text = text.replacing(sessionStampIDRegex, with: "")
        text = text.replacing(keywordTagRegex, with: "")
        text = text.replacing(keyValueDebugRegex, with: "")
        text = text.replacing(cardStatusPrefixRegex, with: "Related task:")
        text = text.replacing(cardIDRegex, with: "another task")
        text = text.replacing(uuidRegex, with: "")
        text = text.replacing(hex32Regex, with: "")
        text = text.replacing(slackChannelIDInParensRegex, with: "")
        text = text.replacing(rawPrefixedIDRegex, with: "")

        // Step 6: Known snake_case status & action mappings (precompiled NSRegularExpression, zero per-call compile)
        let workingReplacement = NSRegularExpression.escapedTemplate(
            for: friendlyAgent.map { "\($0) is on it" } ?? "Agent is on it"
        )
        text = replaceMatches(in: text, regex: agentWorkingRegex, template: workingReplacement)
        for entry in compiledKnownReplacements {
            text = replaceMatches(in: text, regex: entry.regex, template: entry.replacement)
        }

        // Step 7: Convert any remaining snake_case identifiers into plain space-separated words
        for match in text.matches(of: genericSnakeCaseRegex).reversed() {
            let word = String(match.1)
            let spaced = word.replacingOccurrences(of: "_", with: " ")
            text.replaceSubrange(match.range, with: spaced)
        }

        // Step 8: Clean up punctuation artifacts left after stripping debug fragments
        text = cleanPunctuationArtifacts(text)

        // Step 9: Restore protected URLs and emails
        for (placeholder, original) in protectedTokens {
            text = text.replacingOccurrences(of: placeholder, with: original)
        }

        let finalResult = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cacheKey {
            humanizeCache.withLock { cache in
                if cache.count >= maxHumanizeCacheEntries {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[cacheKey] = finalResult
            }
        }
        return finalResult
    }

    // MARK: - Helpers

    private static func isUnsafeControlScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v == 0x09 || v == 0x0A || v == 0x0D { return false }
        return v < 0x20 || v == 0x7F
    }

    private static func ensureRoleAgentSuffixIfNeeded(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Your agent" }
        let lower = trimmed.lowercased()
        let keepAsIsTokens = [
            "agent", "bot", "code", "codex", "claude", "gemini", "grok",
            "sales-agent", "brain", "chief", "assistant", "chief"
        ]
        if keepAsIsTokens.contains(where: { lower.contains($0) }) {
            return trimmed
        }
        return "\(trimmed) Agent"
    }

    private static func cleanPunctuationArtifacts(_ input: String) -> String {
        let lines = input.components(separatedBy: .newlines).map { rawLine -> String in
            var line = rawLine
            for cleanup in compiledPunctuationCleanups {
                line = replaceMatches(in: line, regex: cleanup.regex, template: cleanup.replacement)
            }
            // Trim stray leading/trailing separators
            line = line.trimmingCharacters(in: .whitespaces)
            while line.hasPrefix(",") || line.hasPrefix(";") || line.hasPrefix("|") || line.hasPrefix("·") {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            while line.hasSuffix(",") || line.hasSuffix(";") || line.hasSuffix("|") || line.hasSuffix("·") || line.hasSuffix("\u{2014}") {
                line = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
            }
            // Remove empty parens again if trimming exposed them
            line = replaceMatches(in: line, regex: emptyParensRegex, template: "")
            return line.trimmingCharacters(in: .whitespaces)
        }

        // Collapse 3+ consecutive blank lines to 1 blank line and trim empty leading/trailing lines
        var result: [String] = []
        var prevBlank = true
        for line in lines {
            if line.isEmpty {
                if !prevBlank {
                    result.append("")
                    prevBlank = true
                }
            } else {
                result.append(line)
                prevBlank = false
            }
        }
        while result.last?.isEmpty == true {
            result.removeLast()
        }
        return result.joined(separator: "\n")
    }

    // MARK: - Self-Test (--selftest-draft-meta)

    static func selfTest() -> [String] {
        var failures: [String] = []

        // 1. Exact prompt jargon examples -> plain output
        let assignedInput = "Assigned to Partnerships (engine=claude, reason: keyword:partner)"
        let assignedOut = humanize(assignedInput)
        if assignedOut != "Partnerships Agent is on it (using Claude)" {
            failures.append("Assigned sample mismatch:\n  expected: 'Partnerships Agent is on it (using Claude)'\n  got:      '\(assignedOut)'")
        }

        let stalledOut = humanize("Stalled")
        if stalledOut != "Not started yet" {
            failures.append("Stalled sample mismatch: got '\(stalledOut)'")
        }

        let retryHandoffOut = humanize("Retry handoff")
        if retryHandoffOut != "Ask again" {
            failures.append("Retry handoff sample mismatch: got '\(retryHandoffOut)'")
        }

        let queuedOut = humanize("Queued")
        if queuedOut != "Waiting for an agent" {
            failures.append("Queued sample mismatch: got '\(queuedOut)'")
        }

        let workingOut = humanize("agent_working", agentName: "Sales Agent")
        if workingOut != "Sales Agent is on it" {
            failures.append("agent_working sample mismatch: got '\(workingOut)'")
        }

        // 2. Shortcode -> real Unicode emoji
        let shortcodeOut = humanize(":white_check_mark: Done :hourglass: :robot: :warning: :question: :envelope: :speech_balloon:")
        if shortcodeOut != "✅ Done ⏳ 🤖 ⚠️ ❓ ✉️ 💬" {
            failures.append("Shortcode decoding mismatch: got '\(shortcodeOut)'")
        }

        // 3. \u escapes (BMP, surrogate pair, Swift \u{...}) decoded & U+FFFD stripped
        let escapedInput = "\\u2705 Done \\uD83D\\uDE80 \\u{1F916} Sales Agent \u{FFFD} ready"
        let escapedOut = humanize(escapedInput)
        if escapedOut != "✅ Done 🚀 🤖 Sales Agent ready" {
            failures.append("Unicode escape decoding mismatch: got '\(escapedOut)'")
        }

        // 4. AttributedString markdown keeps emoji intact
        let attributed = markdownAttributed("**Done** :white_check_mark: \\uD83D\\uDE80")
        let attrString = String(attributed.characters)
        if !attrString.contains("✅") || !attrString.contains("🚀") {
            failures.append("AttributedString markdown lost emoji: got '\(attrString)'")
        }

        // 5. Heavy jargon torture samples -> NO banned word or raw ID survives
        let jargonSamples = [
            "Assigned to Partnerships (engine=claude, reason: keyword:partner, task_type=outreach, privacy=client)",
            "Stalled: no ack after handoff; waiting for pickup on card-fd95225c8c (session_id=sess-99887766, page_id=11111111-2222-3333-4444-555555555501)",
            "Router selected engine=codex from ~/.taskboard/logs/events.jsonl via launchd webhook",
            "Step 1: agent_working | checking_stripe_status (task_type=billing, privacy=private, keyword:invoice)",
            "Dispatched: 11:06 to .taskboard via brain-host (C0123456789) run-abc12345 11111111222233334444555555555501"
        ]

        let bannedPatterns: [(label: String, pattern: String)] = [
            ("task_type=", #"(?i)task_type="#),
            ("privacy=", #"(?i)privacy="#),
            ("keyword:", #"(?i)keyword:"#),
            ("handoff", #"(?i)\bhand-?offs?\b"#),
            ("pickup", #"(?i)\bpick-?ups?\b"#),
            ("ack", #"(?i)\back(?:ed)?\b"#),
            ("stalled", #"(?i)\bstalled\b"#),
            ("router", #"(?i)\brouter\b"#),
            ("engine", #"(?i)\bengines?\b"#),
            ("jsonl", #"(?i)jsonl"#),
            ("launchd", #"(?i)\blaunchd\b"#),
            ("webhook", #"(?i)\bwebhooks?\b"#),
            ("session_id", #"(?i)session_id"#),
            ("page_id", #"(?i)page_id"#),
            ("card id", #"(?i)\bcard-[0-9a-f]{6,}\b"#),
            ("uuid", #"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#),
            ("hex32", #"\b[0-9a-fA-F]{32}\b"#),
            ("snake_case", #"\b[a-z]+_[a-z0-9_]+\b"#),
            ("unicode escape", #"\\u(?:\{[0-9A-Fa-f]+\}|[0-9A-Fa-f]{4})"#),
            ("replacement char", "\u{FFFD}")
        ]

        for sample in jargonSamples {
            let cleaned = humanize(sample, agentName: "Sales Agent")
            if cleaned.isEmpty {
                failures.append("Humanized output unexpectedly empty for sample: '\(sample)'")
                continue
            }
            for banned in bannedPatterns {
                if cleaned.range(of: banned.pattern, options: .regularExpression) != nil {
                    failures.append("Banned token '\(banned.label)' survived in '\(cleaned)' (from '\(sample)')")
                }
            }
        }

        // 6. Client-facing draft body MUST remain completely untouched by V2DraftParser
        let clientBody = "Hi Chris,\n\nOur router engine supports keyword:partner tracking and webhook alerts via jsonl export.\n\nBest,\nAlex"
        let draftRaw = """
        To: Chris Brewer <chris@orbitcommerce.example>
        Subject: Integration details

        \(clientBody)
        """
        let draftItem = TodoItem(title: "Reply to Chris")
        if let parsed = V2DraftParser.parseUncached(item: draftItem, overrideRaw: draftRaw),
           case let .email(emailDraft) = parsed.kind {
            if emailDraft.body != clientBody || emailDraft.toEmailDraft().body != clientBody {
                failures.append("Email draft body was altered!\n  expected: \(clientBody.debugDescription)\n  got:      \(emailDraft.body.debugDescription)")
            }
        } else {
            failures.append("Email draft fixture failed to parse in V2PlainText.selfTest")
        }

        let slackBody = "Hey Nick — our webhook engine & jsonl feed are ready for pickup."
        let slackRaw = """
        Channel type: Slack
        Workspace: acmeanalytics
        Channel: #acme-meridianmetalsgroup (C0123456789)

        \(slackBody)
        """
        let slackItem = TodoItem(title: "Slack Nick", source: "Slack")
        if let parsed = V2DraftParser.parseUncached(item: slackItem, overrideRaw: slackRaw),
           case let .slack(slackDraft) = parsed.kind {
            if slackDraft.body != slackBody || slackDraft.clipboardText != slackBody {
                failures.append("Slack draft body was altered!\n  expected: \(slackBody.debugDescription)\n  got:      \(slackDraft.body.debugDescription)")
            }
        } else {
            failures.append("Slack draft fixture failed to parse in V2PlainText.selfTest")
        }

        // 7. File paths, session IDs, and raw CLI/test runner jargon MUST be stripped
        let techJargonSample = "Opened ~/Brain/sessions/s-20261124-093836-73f769/preview/index.html in Google Chrome (open -a \"Google Chrome\" exited with code 0). Running `node --test preview/` directly under Node.js v26.7.0 errors with MODULE_NOT_FOUND because Node 26 expects a test file path rather than a bare directory, while `node --test preview/page.test.mjs` ran all 10 checks and passed 10/10 (0 failed, 37.2ms)."
        let cleanedTech = humanize(techJargonSample)
        for forbidden in ["~/Brain/sessions", "s-20261124-093836-73f769", "preview/index.html", "node --test", "MODULE_NOT_FOUND", "Node.js", "exited with code", "37.2ms"] {
            if cleanedTech.localizedCaseInsensitiveContains(forbidden) {
                failures.append("Technical jargon '\(forbidden)' survived in V2PlainText.humanize: '\(cleanedTech)'")
            }
        }

        return failures
    }
}
#endif
