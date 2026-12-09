#if os(macOS)
import AppKit
import Foundation
import os
import Shared
import SwiftUI

// MARK: - Block Model

struct V2RichBulletItem: Equatable, Sendable {
    let level: Int
    let text: String
}

struct V2RichNumberedItem: Equatable, Sendable {
    let number: String
    let text: String
}

enum V2RichCalloutKind: Equatable, Sendable {
    case proactiveIdea
    case question
    case note
}

enum V2RichMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([V2RichBulletItem])
    case numbered([V2RichNumberedItem])
    case table(headers: [String], rows: [[String]])
    case callout(kind: V2RichCalloutKind, text: String)
    case quote(String)
    case code(language: String?, content: String)
    case divider
}

// MARK: - Deterministic Markdown + Table Block Parser

enum V2RichMarkdownParser {
    private static let tableDividerRegex = #/^\s*\|?\s*:?[-–—]{1,}:?\s*(?:\|\s*:?[-–—]{1,}:?\s*)+\|?\s*$/#
    private static let horizontalRuleRegex = #/^\s*(?:---+|\*\*\*+|___+)\s*$/#
    private static let headingRegex = #/^(#{1,6})\s+(.+)$/#
    private static let bulletRegex = #/^(?:[-*•]|\u{2022})\s+(.+)$/#
    private static let numberedRegex = #/^(\d{1,3})[.)]\s+(.+)$/#
    private static let standaloneBoldHeaderRegex = #/^\*\*([^*]{2,64}:?)\*\*:?$/#
    private static let leadInBoldRegex = #/^([A-Za-z0-9][A-Za-z0-9 &'’/()\-]{1,36}:)(\s+.+)$/#
    private static let relLinkRegex = #/\[([^\]]+)\]\((\/[^\s)]+)\)/#
    private static let domainRegex = #/(?i)\b((?:[a-z0-9-]+\.)+(?:com|ai|io|org|co|net|dev|app|co\.uk))\b/#

    private static let parseCache = OSAllocatedUnfairLock(initialState: [String: [V2RichMarkdownBlock]]())
    private struct InlineCacheKey: Hashable {
        let raw: String
        let agentName: String
        let autoBoldLeadIn: Bool
        let baseDomain: String
    }
    private static let inlineCache = OSAllocatedUnfairLock(initialState: [InlineCacheKey: AttributedString]())

    /// Parses Markdown into structured blocks BEFORE any pipe-destroying sanitization runs.
    /// Supports standard GFM pipe tables (`A | B` / `| A | B |` + `---|---`) AND pre-flattened
    /// middot tables (`A · B` + `---|---`) so tables always render as real visual grids.
    static func parse(_ raw: String) -> [V2RichMarkdownBlock] {
        let cacheable = raw.utf8.count <= 24_000
        if cacheable, let cached = parseCache.withLock({ $0[raw] }) {
            return cached
        }
        let blocks = parseUncached(raw)
        if cacheable {
            parseCache.withLock { cache in
                if cache.count >= 256 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[raw] = blocks
            }
        }
        return blocks
    }

    private static func parseUncached(_ raw: String) -> [V2RichMarkdownBlock] {
        let normalized = V2PlainText.decodeEmojiAndEscapes(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        let lines = normalized.components(separatedBy: "\n")
        var blocks: [V2RichMarkdownBlock] = []
        var pendingParagraph: [String] = []
        var pendingBullets: [V2RichBulletItem] = []
        var pendingNumbered: [V2RichNumberedItem] = []
        var pendingQuote: [String] = []

        func flushParagraph() {
            let joined = pendingParagraph.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            pendingParagraph = []
        }

        func flushBullets() {
            if !pendingBullets.isEmpty {
                blocks.append(.bullets(pendingBullets))
                pendingBullets = []
            }
        }

        func flushNumbered() {
            if !pendingNumbered.isEmpty {
                blocks.append(.numbered(pendingNumbered))
                pendingNumbered = []
            }
        }

        func flushQuote() {
            let joined = pendingQuote.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.quote(joined))
            }
            pendingQuote = []
        }

        func flushAll() {
            flushParagraph()
            flushBullets()
            flushNumbered()
            flushQuote()
        }

        var idx = 0
        while idx < lines.count {
            let rawLine = lines[idx]
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            // 1. Fenced code block
            if line.hasPrefix("```") {
                flushAll()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1
                        break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                let codeContent = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !codeContent.isEmpty {
                    blocks.append(.code(language: lang.isEmpty ? nil : lang, content: codeContent))
                }
                continue
            }

            // 2. Blank line
            if line.isEmpty {
                flushAll()
                idx += 1
                continue
            }

            // 3. Markdown Table (header line + `---|---` divider line + 1+ data rows)
            if idx + 1 < lines.count {
                let nextLine = lines[idx + 1].trimmingCharacters(in: .whitespaces)
                if nextLine.wholeMatch(of: tableDividerRegex) != nil {
                    let expectedCols = splitTableRow(nextLine, delimiter: "|").count
                    let usesMiddot = !line.contains("|") && line.contains(" · ")
                    let delimiter = usesMiddot ? " · " : "|"
                    let headers = splitTableRow(line, delimiter: delimiter, maxColumns: expectedCols)

                    if headers.count >= 2 {
                        let startIdx = idx
                        var scanIdx = idx + 2
                        var rows: [[String]] = []
                        while scanIdx < lines.count {
                            let rowRaw = lines[scanIdx].trimmingCharacters(in: .whitespaces)
                            if rowRaw.isEmpty
                                || rowRaw.hasPrefix("#")
                                || rowRaw.hasPrefix("```")
                                || rowRaw.wholeMatch(of: horizontalRuleRegex) != nil {
                                break
                            }
                            let rowDelim: String
                            if rowRaw.contains("|") {
                                rowDelim = "|"
                            } else if usesMiddot && rowRaw.contains(" · ") {
                                rowDelim = " · "
                            } else {
                                break
                            }
                            var cells = splitTableRow(rowRaw, delimiter: rowDelim, maxColumns: headers.count)
                            while cells.count < headers.count {
                                cells.append("")
                            }
                            if cells.count > headers.count {
                                let head = Array(cells.prefix(headers.count - 1))
                                let tail = cells.dropFirst(headers.count - 1).joined(separator: " · ")
                                cells = head + [tail]
                            }
                            rows.append(cells)
                            scanIdx += 1
                        }
                        if !rows.isEmpty {
                            flushAll()
                            blocks.append(.table(headers: headers, rows: rows))
                            idx = scanIdx
                            continue
                        } else {
                            // Header-only table with no data rows: keep idx at startIdx so the line after divider is not skipped
                            idx = startIdx
                        }
                    }
                }
            }

            // 3b. Divider-less pipe table fallback (e.g. Notion/LLM rows starting & ending with `|`)
            if line.hasPrefix("|") && line.hasSuffix("|") && idx + 1 < lines.count {
                let candidateHeaders = splitTableRow(line, delimiter: "|")
                let nextTrimmed = lines[idx + 1].trimmingCharacters(in: .whitespaces)
                if candidateHeaders.count >= 2,
                   nextTrimmed.hasPrefix("|"),
                   nextTrimmed.hasSuffix("|"),
                   nextTrimmed.wholeMatch(of: tableDividerRegex) == nil {
                    let nextCells = splitTableRow(nextTrimmed, delimiter: "|")
                    if nextCells.count == candidateHeaders.count {
                        var scanIdx = idx + 1
                        var rows: [[String]] = []
                        while scanIdx < lines.count {
                            let rowRaw = lines[scanIdx].trimmingCharacters(in: .whitespaces)
                            if rowRaw.isEmpty || !rowRaw.hasPrefix("|") || !rowRaw.hasSuffix("|") {
                                break
                            }
                            if rowRaw.wholeMatch(of: tableDividerRegex) != nil {
                                scanIdx += 1
                                continue
                            }
                            var cells = splitTableRow(rowRaw, delimiter: "|")
                            while cells.count < candidateHeaders.count { cells.append("") }
                            if cells.count > candidateHeaders.count {
                                let head = Array(cells.prefix(candidateHeaders.count - 1))
                                let tail = cells.dropFirst(candidateHeaders.count - 1).joined(separator: " · ")
                                cells = head + [tail]
                            }
                            rows.append(cells)
                            scanIdx += 1
                        }
                        if !rows.isEmpty {
                            flushAll()
                            blocks.append(.table(headers: candidateHeaders, rows: rows))
                            idx = scanIdx
                            continue
                        }
                    }
                }
            }

            // Skip stray table divider lines if header wasn't matched
            if line.wholeMatch(of: tableDividerRegex) != nil {
                flushAll()
                idx += 1
                continue
            }

            // 4. Horizontal divider
            if line.wholeMatch(of: horizontalRuleRegex) != nil {
                flushAll()
                blocks.append(.divider)
                idx += 1
                continue
            }

            // 5. Headings (# / ## / ### / ####)
            if let hm = line.firstMatch(of: headingRegex) {
                flushAll()
                let level = hm.1.count
                let title = String(hm.2).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    blocks.append(.heading(level: level, text: title))
                }
                idx += 1
                continue
            }

            // 6. Blockquote
            if line.hasPrefix("> ") || line == ">" {
                flushParagraph()
                flushBullets()
                flushNumbered()
                let content = line.hasPrefix("> ") ? String(line.dropFirst(2)) : ""
                pendingQuote.append(content)
                idx += 1
                continue
            }

            // 7. Bullet item (- / * / •), preserving indentation level for nested sub-bullets
            if let bm = line.firstMatch(of: bulletRegex) {
                flushParagraph()
                flushNumbered()
                flushQuote()
                let leadingSpaces = rawLine.prefix { $0 == " " || $0 == "\t" }.reduce(0) { acc, ch in
                    acc + (ch == "\t" ? 4 : 1)
                }
                let indentLevel = min(2, leadingSpaces / 2)
                let itemText = String(bm.1).trimmingCharacters(in: .whitespaces)
                let lower = itemText.replacingOccurrences(of: "**", with: "").lowercased()
                if indentLevel == 0 && (lower.hasPrefix("proactive idea") || lower.hasPrefix("proactive suggestion")) {
                    flushBullets()
                    blocks.append(.callout(kind: .proactiveIdea, text: itemText))
                } else if !itemText.isEmpty {
                    pendingBullets.append(V2RichBulletItem(level: indentLevel, text: itemText))
                }
                idx += 1
                continue
            }

            // 8. Numbered list item (1. / 2) )
            if let nm = line.firstMatch(of: numberedRegex) {
                flushParagraph()
                flushBullets()
                flushQuote()
                let text = String(nm.2).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    pendingNumbered.append(V2RichNumberedItem(number: String(nm.1), text: text))
                }
                idx += 1
                continue
            }

            // 9. Standalone short bold section header (**Why this matters:**)
            if line.count <= 72,
               let bh = line.firstMatch(of: standaloneBoldHeaderRegex) {
                flushAll()
                blocks.append(.heading(level: 3, text: String(bh.1).trimmingCharacters(in: .whitespaces)))
                idx += 1
                continue
            }

            // 10. Normal prose line
            flushBullets()
            flushNumbered()
            flushQuote()
            pendingParagraph.append(line)
            idx += 1
        }

        flushAll()
        return blocks
    }

    static func splitTableRow(_ raw: String, delimiter: String, maxColumns: Int? = nil) -> [String] {
        var trimmed = raw.trimmingCharacters(in: .whitespaces)
        if delimiter == "|" {
            if trimmed.hasPrefix("|") { trimmed = String(trimmed.dropFirst()) }
            if trimmed.hasSuffix("|") { trimmed = String(trimmed.dropLast()) }
        }
        let parts = trimmed.components(separatedBy: delimiter)
            .map { $0.trimmingCharacters(in: .whitespaces) }

        if let maxColumns, maxColumns >= 2, delimiter == " · ", parts.count > maxColumns {
            // Preserve the first (maxColumns - 1) columns and keep remaining middots inside the last cell
            let prefix = Array(parts.prefix(maxColumns - 1))
            let tail = parts.dropFirst(maxColumns - 1).joined(separator: " · ")
            return prefix + [tail]
        }
        return parts
    }

    // MARK: - Inline Markdown Builder

    /// Builds rich inline `AttributedString` with real bold, italic, inline code, safe allowlisted links,
    /// automatic bold lead-ins (`Label: value`), and safe repair of unclosed `**`.
    static func inlineAttributed(
        _ raw: String,
        agentName: String? = nil,
        autoBoldLeadIn: Bool = false,
        baseDomain: String? = nil
    ) -> AttributedString {
        let key: InlineCacheKey? = raw.utf8.count <= 4096
            ? InlineCacheKey(raw: raw, agentName: agentName ?? "", autoBoldLeadIn: autoBoldLeadIn, baseDomain: baseDomain ?? "")
            : nil
        if let key, let cached = inlineCache.withLock({ $0[key] }) {
            return cached
        }

        var text = V2PlainText.humanizePreservingMarkdown(raw, agentName: agentName)
        guard !text.isEmpty else { return AttributedString("") }

        // Resolve relative markdown links `[label](/blog/foo)` cleanly:
        // if we know a baseDomain (e.g. example.com), make clickable; otherwise display clean label without raw `(/path)`.
        text = normalizeRelativeMarkdownLinks(text, baseDomain: baseDomain)

        // Repair single orphan `**` markers without corrupting inline code or valid bold spans
        text = repairUnbalancedBold(text)

        // Optionally bold short lead-in label (`Best play today: ...`, `Why: ...`, `Slug: ...`)
        if autoBoldLeadIn && !text.hasPrefix("**") {
            if let match = text.firstMatch(of: leadInBoldRegex) {
                let prefix = String(match.1)
                let rest = String(match.2)
                if !prefix.lowercased().hasPrefix("http") {
                    text = "**\(prefix)**\(rest)"
                }
            }
        }

        let result: AttributedString
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            result = styledInlineAttributed(parsed)
        } else {
            result = AttributedString(text.replacingOccurrences(of: "**", with: ""))
        }

        if let key {
            inlineCache.withLock { cache in
                if cache.count >= 512 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[key] = result
            }
        }
        return result
    }

    private static func styledInlineAttributed(_ input: AttributedString) -> AttributedString {
        var out = input
        for run in out.runs {
            if let link = run.link {
                if V2PlainText.isSafeWebOrMailURL(link) {
                    out[run.range].foregroundColor = V2Theme.focusBlue
                    out[run.range].underlineStyle = .single
                } else {
                    // Security: strip non-allowlisted schemes (file://, smb://, applescript://, etc.)
                    out[run.range].link = nil
                }
            }
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                out[run.range].font = .system(size: 12, weight: .medium, design: .monospaced)
                out[run.range].backgroundColor = V2Theme.surfaceRaised
            }
        }
        return out
    }

    private static func normalizeRelativeMarkdownLinks(_ input: String, baseDomain: String?) -> String {
        var out = input
        for match in out.matches(of: relLinkRegex).reversed() {
            let label = String(match.1)
            let path = String(match.2)
            if let baseDomain, !baseDomain.isEmpty {
                let trimmed = baseDomain.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                let cleanDomain = trimmed.hasPrefix("http") ? trimmed : "https://\(trimmed)"
                out.replaceSubrange(match.range, with: "[\(label)](\(cleanDomain)\(path))")
            } else {
                out.replaceSubrange(match.range, with: label)
            }
        }
        return out
    }

    private static func repairUnbalancedBold(_ input: String) -> String {
        // Count `**` outside inline code spans (`...`)
        var outsideCodeCount = 0
        var inCode = false
        var idx = input.startIndex
        while idx < input.endIndex {
            let ch = input[idx]
            if ch == "`" {
                inCode.toggle()
                idx = input.index(after: idx)
                continue
            }
            if !inCode && ch == "*" {
                let next = input.index(after: idx)
                if next < input.endIndex && input[next] == "*" {
                    outsideCodeCount += 1
                    idx = input.index(after: next)
                    continue
                }
            }
            idx = input.index(after: idx)
        }
        guard outsideCodeCount % 2 != 0 else { return input }
        // Only repair a single orphan opener at the start (`**Primary how to track...`)
        if outsideCodeCount == 1, input.hasPrefix("**") {
            let after = String(input.dropFirst(2))
            if let colon = after.firstIndex(of: ":"), after.distance(from: after.startIndex, to: colon) <= 36 {
                let nextIdx = after.index(after: colon)
                return "**" + after[..<nextIdx] + "**" + after[nextIdx...]
            }
            if let space = after.firstIndex(of: " "), after.distance(from: after.startIndex, to: space) <= 18 {
                let word = String(after[..<space])
                let rest = String(after[space...])
                return "**\(word)**\(rest)"
            }
        }
        return input.replacingOccurrences(of: "**", with: "")
    }

    /// Detects a likely primary website domain mentioned in text (e.g. `example.com`) while ignoring email domains (`@gmail.com`).
    static func detectBaseDomain(in text: String) -> String? {
        for m in text.matches(of: domainRegex) {
            let domain = String(m.1).lowercased()
            // Double-check character immediately preceding the match is not `@`
            if m.range.lowerBound > text.startIndex {
                let prev = text[text.index(before: m.range.lowerBound)]
                if prev == "@" { continue }
            }
            return domain
        }
        return nil
    }

    // MARK: - Self-Test

    static func selfTest() -> [String] {
        var failures: [String] = []

        // 1. Both pipe and middot tables parse into real `.table` blocks
        let pipeSample = """
        ## Why this, why now

        Signal | Evidence
        ---|---
        Unanswered how-to demand | 14 searches showed **0 clicks** at `/ai-models/perplexity-tracker`.
        Wrong page answering it | Only the product page ranked.
        """
        let pipeBlocks = parse(pipeSample)
        let hasHeading = pipeBlocks.contains { if case .heading(2, "Why this, why now") = $0 { return true }; return false }
        let hasTable = pipeBlocks.contains {
            if case let .table(headers, rows) = $0 {
                return headers == ["Signal", "Evidence"] && rows.count == 2 && rows[0][0] == "Unanswered how-to demand"
            }
            return false
        }
        if !hasHeading || !hasTable {
            failures.append("Pipe table parsing failed: \(pipeBlocks)")
        }

        let middotSample = """
        Signal · Evidence
        ---|---
        Unanswered how-to demand · In the last export, 14 searches showed **0 clicks**.
        Open slot · Nothing booked after 23 Nov.
        """
        let middotBlocks = parse(middotSample)
        let hasMiddotTable = middotBlocks.contains {
            if case let .table(headers, rows) = $0 {
                return headers == ["Signal", "Evidence"] && rows.count == 2 && rows[1][0] == "Open slot"
            }
            return false
        }
        if !hasMiddotTable {
            failures.append("Middot table parsing failed: \(middotBlocks)")
        }

        // 2. Unclosed `**` is repaired cleanly (no raw `**` leaks)
        let brokenBold = inlineAttributed("**Primary how to track brand mentions in Perplexity")
        if String(brokenBold.characters).contains("**") {
            failures.append("Broken bold leaked raw asterisks: \(String(brokenBold.characters))")
        }

        // 3. Relative markdown links never leak raw `](/path)`
        let rel = inlineAttributed("Read [how to rank](/blog/how-to-rank) today.", baseDomain: "example.com")
        if String(rel.characters).contains("/blog/how-to-rank") || String(rel.characters).contains("[") {
            failures.append("Relative markdown link leaked raw syntax: \(String(rel.characters))")
        }

        // 4. Security: dangerous URL schemes in Markdown links are stripped
        let dangerous = inlineAttributed("Click [evil](file:///etc/passwd) or [script](applescript://run).")
        for run in dangerous.runs {
            if let link = run.link {
                failures.append("Unsafe URL scheme survived markdown rendering: \(link.absoluteString)")
            }
        }

        // 5. Header-only table does not drop the line following the divider
        let headerOnly = "| Col A | Col B |\n|---|---|\nImportant next line"
        let headerOnlyBlocks = parse(headerOnly)
        let keptNextLine = headerOnlyBlocks.contains {
            if case let .paragraph(p) = $0 { return p.contains("Important next line") }
            return false
        }
        if !keptNextLine {
            failures.append("Header-only table dropped following line: \(headerOnlyBlocks)")
        }

        // 6. detectBaseDomain ignores email domains (@gmail.com) and picks the site domain
        let dom = detectBaseDomain(in: "Contact alex@example.com about example.com guides")
        if dom != "example.com" {
            failures.append("detectBaseDomain picked wrong domain: \(String(describing: dom))")
        }

        // 7. Divider-less pipe table & nested sub-bullets parse cleanly
        let dividerlessSample = """
        | Client | Status | Next step |
        | AcmeStaff | Waiting | Follow up Monday |
        | Beacon Care | Ready | Send monthly report |

        - Parent bullet
          - Nested child bullet
        """
        let divBlocks = parse(dividerlessSample)
        let hasDividerlessTable = divBlocks.contains {
            if case let .table(h, r) = $0 {
                return h == ["Client", "Status", "Next step"] && r.count == 2 && r[1][0] == "Beacon Care"
            }
            return false
        }
        let hasNestedBullets = divBlocks.contains {
            if case let .bullets(items) = $0 {
                return items.count == 2 && items[0].level == 0 && items[1].level == 1
            }
            return false
        }
        if !hasDividerlessTable {
            failures.append("Divider-less pipe table parsing failed: \(divBlocks)")
        }
        if !hasNestedBullets {
            failures.append("Nested sub-bullet parsing failed: \(divBlocks)")
        }

        return failures
    }
}

// MARK: - Rich SwiftUI Markdown View

struct V2RichMarkdownView: View {
    let rawMarkdown: String
    var agentName: String? = nil
    var compact: Bool = false
    var baseDomain: String? = nil

    @State private var copiedCodeIndex: Int?

    var body: some View {
        let blocks = V2RichMarkdownParser.parse(rawMarkdown)
        let domain = baseDomain ?? V2RichMarkdownParser.detectBaseDomain(in: rawMarkdown)
        let bodySize: CGFloat = compact ? 13 : 13.5
        let bodyFont = Font.system(size: bodySize, weight: .regular)
        let blockSpacing: CGFloat = compact ? 10 : 12

        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                switch block {
                case let .heading(level, title):
                    let fontSize: CGFloat = {
                        switch level {
                        case 1: return compact ? 15 : 16.5
                        case 2: return compact ? 13.5 : 14.5
                        default: return compact ? 13 : 13.5
                        }
                    }()
                    Text(V2RichMarkdownParser.inlineAttributed(title, agentName: agentName, baseDomain: domain))
                        .font(.system(size: fontSize, weight: level == 1 ? .bold : .semibold))
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, idx == 0 ? 0 : (level == 1 ? 8 : 5))

                case let .paragraph(text):
                    let parsedLinks = V2TextHelpers.links(in: text)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(V2RichMarkdownParser.inlineAttributed(text, agentName: agentName, baseDomain: domain))
                            .font(bodyFont)
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineSpacing(compact ? 4 : 4.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if !parsedLinks.urls.isEmpty && !text.contains("](") {
                            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                ForEach(parsedLinks.urls, id: \.self) { url in
                                    V2LinkPill(url: url)
                                }
                            }
                        }
                    }

                case let .bullets(items):
                    VStack(alignment: .leading, spacing: compact ? 6.5 : 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                if item.level > 0 {
                                    Circle()
                                        .strokeBorder(V2Theme.textTertiary, lineWidth: 1.1)
                                        .frame(width: 4.5, height: 4.5)
                                        .offset(y: -2)
                                } else {
                                    Circle()
                                        .fill(V2Theme.textTertiary)
                                        .frame(width: 4.5, height: 4.5)
                                        .offset(y: -2)
                                }
                                Text(V2RichMarkdownParser.inlineAttributed(
                                    item.text,
                                    agentName: agentName,
                                    autoBoldLeadIn: true,
                                    baseDomain: domain
                                ))
                                .font(bodyFont)
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(compact ? 3.5 : 4.5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.leading, CGFloat(item.level) * 15)
                        }
                    }
                    .padding(.leading, 2)

                case let .numbered(items):
                    VStack(alignment: .leading, spacing: compact ? 7 : 8.5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(item.number).")
                                    .font(.system(size: compact ? 12 : 12.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(V2Theme.textTertiary)
                                    .frame(minWidth: 18, alignment: .trailing)
                                Text(V2RichMarkdownParser.inlineAttributed(
                                    item.text,
                                    agentName: agentName,
                                    autoBoldLeadIn: true,
                                    baseDomain: domain
                                ))
                                .font(bodyFont)
                                .foregroundStyle(V2Theme.textPrimary)
                                .lineSpacing(compact ? 3.5 : 4.5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                case let .table(headers, rows):
                    V2MarkdownTableView(
                        headers: headers,
                        rows: rows,
                        agentName: agentName,
                        compact: compact,
                        baseDomain: domain
                    )

                case let .callout(kind, text):
                    calloutView(kind: kind, text: text, domain: domain, bodyFont: bodyFont)

                case let .quote(text):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(V2Theme.borderStrong)
                            .frame(width: 3)
                        Text(V2RichMarkdownParser.inlineAttributed(text, agentName: agentName, baseDomain: domain))
                            .font(bodyFont)
                            .foregroundStyle(V2Theme.textSecondary)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)

                case let .code(language, content):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Text(language?.isEmpty == false ? language! : "Code")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(V2Theme.textTertiary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(content, forType: .string)
                                copiedCodeIndex = idx
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    if copiedCodeIndex == idx { copiedCodeIndex = nil }
                                }
                            } label: {
                                Text(copiedCodeIndex == idx ? "Copied" : "Copy")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(V2Theme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(V2Theme.surfaceRaised)

                        Rectangle().fill(V2Theme.border).frame(height: 1)

                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(content)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(V2Theme.textPrimary)
                                .textSelection(.enabled)
                                .padding(10)
                        }
                        .background(V2Theme.surfaceSubtle)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(V2Theme.border, lineWidth: 1)
                    )

                case .divider:
                    Rectangle()
                        .fill(V2Theme.border)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func calloutView(
        kind: V2RichCalloutKind,
        text: String,
        domain: String?,
        bodyFont: Font
    ) -> some View {
        let iconName: String
        let accent: Color
        switch kind {
        case .proactiveIdea:
            iconName = "lightbulb.fill"
            accent = V2Theme.focusBlue
        case .question:
            iconName = "questionmark.circle.fill"
            accent = V2Theme.revisionOrange
        case .note:
            iconName = "info.circle.fill"
            accent = V2Theme.textSecondary
        }

        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.top, 2.5)
            Text(V2RichMarkdownParser.inlineAttributed(
                text,
                agentName: agentName,
                autoBoldLeadIn: true,
                baseDomain: domain
            ))
            .font(bodyFont)
            .foregroundStyle(V2Theme.textPrimary)
            .lineSpacing(4)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accent.opacity(0.30), lineWidth: 1)
        )
    }
}

// MARK: - Native SwiftUI Visual Table Renderer

struct V2MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]
    var agentName: String? = nil
    var compact: Bool = false
    var baseDomain: String? = nil

    /// For 2-column Signal / Evidence tables where col 0 is short keys and col 1 is rich prose,
    /// give col 0 a clean fixed-proportion column so col 1 gets generous reading room.
    private var usesKeyValueTwoColumnLayout: Bool {
        guard headers.count == 2 else { return false }
        let avgFirst = rows.map { $0.first?.count ?? 0 }.reduce(0, +) / max(1, rows.count)
        let avgSecond = rows.map { $0.count > 1 ? $0[1].count : 0 }.reduce(0, +) / max(1, rows.count)
        return avgFirst <= 42 && avgSecond >= max(45, avgFirst * 2)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let longestRowChars = rows.map { $0.reduce(0) { $0 + $1.count } }.max() ?? 0
        let needsHorizontalScroll = headers.count >= (compact ? 4 : 5)
            || (compact && headers.count == 3 && longestRowChars > 46)

        Group {
            if needsHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableGrid
                        .frame(minWidth: CGFloat(headers.count) * (compact ? 128 : 155))
                }
            } else {
                tableGrid
            }
        }
        .background(V2Theme.surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(V2Theme.border, lineWidth: 1))
    }

    private var tableGrid: some View {
        let hPad: CGFloat = compact ? 10 : 12
        let vPad: CGFloat = compact ? 8 : 9.5
        let cellFont: Font = .system(size: compact ? 12 : 12.5)
        let keyColWidth: CGFloat = compact ? 132 : 184
        let isKeyValueLayout = usesKeyValueTwoColumnLayout

        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            // Header row
            GridRow {
                ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, header in
                    HStack(spacing: 0) {
                        if colIdx > 0 {
                            Rectangle()
                                .fill(V2Theme.borderSubtle)
                                .frame(width: 1)
                        }
                        Text(V2RichMarkdownParser.inlineAttributed(header, agentName: agentName, baseDomain: baseDomain))
                            .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                            .foregroundStyle(V2Theme.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, hPad)
                            .padding(.vertical, vPad)
                            .frame(
                                minWidth: (isKeyValueLayout && colIdx == 0) ? keyColWidth : nil,
                                maxWidth: (isKeyValueLayout && colIdx == 0) ? keyColWidth : .infinity,
                                alignment: .topLeading
                            )
                    }
                    .background(V2Theme.surfaceSubtle)
                }
            }

            Rectangle()
                .fill(V2Theme.border)
                .frame(height: 1)
                .gridCellUnsizedAxes([.horizontal])

            // Data rows
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                if rowIdx > 0 {
                    Rectangle()
                        .fill(V2Theme.borderSubtle)
                        .frame(height: 1)
                        .gridCellUnsizedAxes([.horizontal])
                }

                let rowBG: Color = rowIdx.isMultiple(of: 2) ? V2Theme.surface : V2Theme.surfaceSubtle.opacity(0.45)

                GridRow {
                    ForEach(Array(headers.indices), id: \.self) { colIdx in
                        let cellText = colIdx < row.count ? row[colIdx] : ""
                        let isKeyColumn = isKeyValueLayout && colIdx == 0

                        HStack(spacing: 0) {
                            if colIdx > 0 {
                                Rectangle()
                                    .fill(V2Theme.borderSubtle)
                                    .frame(width: 1)
                            }
                            Text(V2RichMarkdownParser.inlineAttributed(
                                cellText,
                                agentName: agentName,
                                baseDomain: baseDomain
                            ))
                            .font(isKeyColumn ? .system(size: compact ? 12 : 12.5, weight: .semibold) : cellFont)
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, hPad)
                            .padding(.vertical, vPad)
                            .frame(
                                minWidth: isKeyColumn ? keyColWidth : nil,
                                maxWidth: isKeyColumn ? keyColWidth : .infinity,
                                maxHeight: .infinity,
                                alignment: .topLeading
                            )
                        }
                        .background(rowBG)
                    }
                }
            }
        }
    }
}

// MARK: - Reusable Structured Plan, Links & Open Questions Cards

struct V2StructuredPlainPlanCards: View {
    let plan: V2StructuredPlan
    var item: TodoItem? = nil
    var agentName: String? = nil
    var compact: Bool = true
    var showSectionHeadings: Bool = true
    var onCopied: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 14) {
            if !plan.steps.isEmpty || !plan.proseBlocks.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    if showSectionHeadings {
                        Text(plan.steps.isEmpty ? "SUGGESTED ACTION" : "PLAN")
                            .font(V2Theme.sectionHeader)
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                    }

                    VStack(alignment: .leading, spacing: compact ? 10 : 12) {
                        ForEach(Array(plan.steps.enumerated()), id: \.offset) { idx, stepText in
                            let parsedStep = V2TextHelpers.links(in: stepText)
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                                    .foregroundStyle(V2Theme.focusBlue)
                                    .frame(width: 20, height: 20)
                                    .background(V2Theme.surfaceRaised, in: Circle())

                                VStack(alignment: .leading, spacing: 5) {
                                    Text(V2RichMarkdownParser.inlineAttributed(
                                        parsedStep.text,
                                        agentName: agentName,
                                        autoBoldLeadIn: true
                                    ))
                                    .font(compact ? .system(size: 13) : V2Theme.bodyRegular)
                                    .foregroundStyle(V2Theme.textPrimary)
                                    .lineSpacing(compact ? 3.5 : 4.5)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)

                                    if !parsedStep.urls.isEmpty {
                                        V2FlowLayout(spacing: 6, lineSpacing: 6) {
                                            ForEach(parsedStep.urls, id: \.self) { url in
                                                V2LinkPill(url: url)
                                            }
                                        }
                                    }
                                }
                            }
                            if idx < plan.steps.count - 1 {
                                Rectangle()
                                    .fill(V2Theme.border.opacity(0.6))
                                    .frame(height: 1)
                                    .padding(.leading, 30)
                            }
                        }

                        ForEach(Array(plan.proseBlocks.enumerated()), id: \.offset) { _, block in
                            V2RichMarkdownView(
                                rawMarkdown: block,
                                agentName: agentName,
                                compact: compact
                            )
                        }
                    }
                    .padding(compact ? 12 : 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }

            if !plan.draftMarkdown.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("DRAFT")
                            .font(V2Theme.sectionHeader)
                            .tracking(0.6)
                            .foregroundStyle(V2Theme.textTertiary)
                        Spacer()
                        V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(plan.draftMarkdown, forType: .string)
                            onCopied?("Draft copied")
                        }
                    }

                    V2RichMarkdownView(
                        rawMarkdown: plan.draftMarkdown,
                        agentName: agentName,
                        compact: compact
                    )
                    .padding(compact ? 13 : 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.border, lineWidth: 1))
                }
            }

            if let embedded = plan.embeddedDraft {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        HStack(spacing: 5) {
                            V2SourceIconView(embedded.channel == .slack ? .slack : .gmail, size: 13)
                            Text(embedded.channel == .slack ? "MESSAGE TO SEND IN SLACK" : "MESSAGE TO SEND BY EMAIL")
                                .font(V2Theme.sectionHeader)
                                .tracking(0.6)
                                .foregroundStyle(V2Theme.textTertiary)
                        }
                        Spacer()
                        if embedded.channel == .slack {
                            V2GhostButton(title: "Copy & open in Slack", systemImage: "bubble.left.and.bubble.right", compact: true) {
                                let tempDraft = V2EditableSlackDraft(
                                    workspace: "",
                                    channel: embedded.slackChannel ?? "",
                                    body: embedded.body
                                )
                                V2SlackOpenHelper.copyAndOpen(draft: tempDraft, item: item) { toast in
                                    onCopied?(toast)
                                }
                            }
                        } else if let gmailURL = V2GmailThreadLink.url(
                            threadID: nil,
                            subject: embedded.subjectLine ?? "",
                            recipient: embedded.toLine.flatMap { V2DraftParser.extractEmails(in: $0).first }
                        ) {
                            V2GhostButton(title: "Gmail", systemImage: "arrow.up.right.square", compact: true) {
                                NSWorkspace.shared.open(gmailURL)
                            }
                        }
                        V2GhostButton(title: "Copy", systemImage: "doc.on.doc", compact: true) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(embedded.clipboardText, forType: .string)
                            onCopied?(embedded.channel == .slack ? "Slack message copied" : "Email text copied")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        if let ch = embedded.slackChannel, !ch.isEmpty {
                            Text("Channel: \(ch)")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        if let to = embedded.toLine, !to.isEmpty {
                            Text("To: \(to)")
                                .font(V2Theme.micro)
                                .foregroundStyle(V2Theme.textSecondary)
                        }
                        if let subj = embedded.subjectLine, !subj.isEmpty {
                            Text("Subject: \(subj)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(V2Theme.textPrimary)
                        }
                        Text(V2PlainText.decodeEmojiAndEscapes(embedded.body))
                            .font(compact ? .system(size: 13) : V2Theme.bodyRegular)
                            .foregroundStyle(V2Theme.textPrimary)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(compact ? 12 : 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(V2Theme.surface, in: V2Theme.cardShape)
                    .overlay(V2Theme.cardShape.strokeBorder(V2Theme.borderStrong, lineWidth: 1))
                }
            }

            if !plan.links.isEmpty {
                V2StructuredLinksSection(links: plan.links)
            }

            if !plan.openQuestions.isEmpty {
                V2OpenQuestionsSection(questions: plan.openQuestions, agentName: agentName)
            }
        }
    }
}

struct V2StructuredLinksSection: View {
    let links: [V2StructuredLink]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("LINKS")
                .font(V2Theme.sectionHeader)
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)

            V2FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(links) { link in
                    if let url = link.url {
                        V2LinkPill(url: url, label: link.label)
                    } else {
                        Text(link.label)
                            .font(V2Theme.micro)
                            .foregroundStyle(V2Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(V2Theme.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(V2Theme.border, lineWidth: 1))
                    }
                }
            }
        }
    }
}

struct V2OpenQuestionsSection: View {
    let questions: [String]
    var agentName: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("OPEN QUESTIONS")
                .font(V2Theme.sectionHeader)
                .tracking(0.6)
                .foregroundStyle(V2Theme.textTertiary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(V2Theme.revisionOrange)
                            .padding(.top, 2)
                        Text(V2RichMarkdownParser.inlineAttributed(
                            question,
                            agentName: agentName,
                            autoBoldLeadIn: true
                        ))
                        .font(V2Theme.bodyRegular)
                        .foregroundStyle(V2Theme.textPrimary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(V2Theme.surfaceSubtle, in: V2Theme.cardShape)
            .overlay(V2Theme.cardShape.strokeBorder(V2Theme.revisionOrange.opacity(0.32), lineWidth: 1))
        }
    }
}
#endif
