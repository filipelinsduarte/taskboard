#if os(macOS)
import AppKit
import Foundation
import os
import Shared
import SwiftUI

/// Text helpers adapted for TaskBoard v2 (copies non-package helpers from Shared without editing Shared).
enum V2TextHelpers {
    private static let markdownLink = #/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/#
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let listPrefix = #/^\s*(?:[-*•]|\d+[.)])\s+/#

    static func links(in raw: String) -> (text: String, urls: [URL]) {
        var replacements: [(range: Range<String.Index>, label: String, url: URL)] = raw.matches(of: markdownLink)
            .compactMap { match in
                guard let url = TodoItem.webURL(String(match.2)) else { return nil }
                return (match.range, String(match.1), url)
            }
        let detected = linkDetector?.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) ?? []
        for match in detected {
            guard let range = Range(match.range, in: raw),
                  !replacements.contains(where: { $0.range.overlaps(range) }),
                  let url = TodoItem.webURL(String(raw[range])) else { continue }
            let label = range == raw.startIndex..<raw.endIndex ? "" : linkLabel(url)
            replacements.append((range, label, url))
        }
        replacements.sort { $0.range.lowerBound < $1.range.lowerBound }
        var text = raw
        for replacement in replacements.reversed() {
            text.replaceSubrange(replacement.range, with: replacement.label)
        }
        var seen: Set<URL> = []
        let urls = replacements.map(\.url).filter { seen.insert($0).inserted }
        return (text.trimmingCharacters(in: .whitespaces), urls)
    }

    static func linkLabel(_ url: URL) -> String {
        let host = url.host ?? ""
        let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return Formatting.title(domain + url.path, limit: 48) ?? domain
    }

    static func cleanStep(_ raw: String) -> (lead: String, body: String) {
        let text = raw.replacing(listPrefix, with: "")
        guard text.count > 110,
              let end = text.firstMatch(of: #/[:.](?=\s|$)/#)?.range.upperBound else {
            return (text, "")
        }
        return (String(text[..<end]), text[end...].trimmingCharacters(in: .whitespaces))
    }

    /// Lightweight parser to surface Slack draft metadata & body for display in TaskBoard v2.
    struct ParsedSlackDraft {
        let workspace: String
        let destination: String
        let body: String
    }

    static func parseSlackDraft(from proposedAction: String?) -> ParsedSlackDraft? {
        guard let raw = proposedAction else { return nil }
        let sanitized = TaskDetailText.sanitize(raw)
        let lines = sanitized.components(separatedBy: "\n")
        var workspace = ""
        var destination = ""
        var bodyLines: [String] = []
        var started = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let stripped = trimmed.replacingOccurrences(of: "**", with: "")
            let lower = stripped.lowercased()
            if lower == "## proposed action" || lower == "proposed action:" { continue }
            if lower == "next steps" || lower == "next steps:" || lower == "### next steps" {
                if started { break }
            }
            if !started {
                if let m = stripped.wholeMatch(of: #/(?i)Workspace:\s*(.*)/#) {
                    workspace = String(m.1).trimmingCharacters(in: .whitespaces)
                    continue
                }
                if let m = stripped.wholeMatch(of: #/(?i)(?:Slack|Channel|DM|To):\s*(.*)/#) {
                    destination = String(m.1).trimmingCharacters(in: .whitespaces)
                    continue
                }
                if stripped.wholeMatch(of: #/(?i)Subject:\s*\(?(?:Slack thread reply|Slack reply|Slack draft|Slack message|Slack DM)\)?/#) != nil {
                    continue
                }
                if trimmed.isEmpty { continue }
                started = true
            }
            bodyLines.append(line)
        }
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !destination.isEmpty else { return nil }
        return ParsedSlackDraft(workspace: workspace, destination: destination, body: body)
    }

    static func dueDisplay(_ item: TodoItem, now: Date = Date()) -> (label: String, isOverdue: Bool)? {
        guard let due = item.due else { return nil }
        let calendar = Calendar.current
        let sameDay = calendar.isDate(due, inSameDayAs: now)
        let overdue = due < now && !(item.hasDateOnlyDue && sameDay) && item.status != .done && item.status != .archived
        if sameDay { return ("Today", overdue) }
        if calendar.isDateInTomorrow(due) { return ("Tomorrow", false) }
        if calendar.isDateInYesterday(due) { return ("Yesterday", overdue) }
        return (due.formatted(date: .abbreviated, time: .omitted), overdue)
    }

    private static let pickedUpFormatterLock: OSAllocatedUnfairLock<DateFormatter> = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "d MMM yyyy"
        return OSAllocatedUnfairLock(initialState: f)
    }()

    private static let firstSeenISORegex = #/(?i)\bfirst\s+seen\s*:?\s*(\d{4}-\d{2}-\d{2})\b/#
    private static let firstSeenDMYRegex = #/(?i)\bfirst\s+seen\s*:?\s*(\d{1,2})\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*(?:\s+(\d{4}))?\b/#
    private static let importIDDateRegex = #/(?i)(\d{1,2})(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)(?:\d{0,2})$/#
    private static let dayMonthInTextRegex = #/(?i)\b(\d{1,2})\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)(?:\s+(202[4-9]))?\b/#

    private static let monthMap: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12
    ]

    /// Formats any date in Your preferred day-month-year format, e.g. `29 Oct 2026`.
    static func formatDayMonthYear(_ date: Date) -> String {
        pickedUpFormatterLock.withLock { $0.string(from: date) }
    }

    /// Resolves the best "first picked up" date for a task:
    /// 1. Explicit `First seen YYYY-MM-DD` / `First seen D MMM YYYY` in notes or proposedAction.
    /// 2. Date encoded in TaskBoard Brain `importID` (e.g. `gb_northstarplan29oct` -> 29 Oct 2026).
    /// 3. For cards bulk-imported during the initial 20 Nov 2026 sync with a hashed importID,
    ///    the earliest commitment/context date mentioned in notes / Agent's take (capped <= createdAt).
    /// 4. Fallback to `item.createdAt` / `record.createdAt`.
    static func firstPickedUpDate(item: TodoItem, record: TaskRecord?) -> Date? {
        let fallbackCreated = item.createdAt ?? record.flatMap { Formatting.dueDate($0.createdAt) }
        let refDate = fallbackCreated ?? Date()
        let cal = Calendar(identifier: .gregorian)
        let refYear = cal.component(.year, from: refDate)

        func makeDate(year: Int, month: Int, day: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day) else { return nil }
            var comps = DateComponents()
            comps.calendar = cal
            comps.timeZone = .current
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = 12
            guard let d = cal.date(from: comps),
                  cal.component(.day, from: d) == day,
                  cal.component(.month, from: d) == month else { return nil }
            return d
        }

        let combinedText = [item.notes ?? "", item.proposedAction ?? ""].joined(separator: "\n")

        // 1. Explicit "First seen YYYY-MM-DD" or "First seen D MMM [YYYY]"
        if let m = combinedText.firstMatch(of: firstSeenISORegex),
           let d = Formatting.dueDate(String(m.1)) {
            return d
        }
        if let m = combinedText.firstMatch(of: firstSeenDMYRegex),
           let day = Int(m.1),
           let month = monthMap[String(m.2).lowercased()] {
            let year = m.3.flatMap { Int($0) } ?? refYear
            if let d = makeDate(year: year, month: month, day: day) {
                return d
            }
        }

        // 2. Date encoded in TaskBoard Brain import_id (e.g. `gb_northstarplan29oct`, `gb_velagoodspipeest23nov01`)
        if let importID = record?.importID?.trimmingCharacters(in: .whitespacesAndNewlines),
           let m = importID.firstMatch(of: importIDDateRegex),
           let day = Int(m.1),
           let month = monthMap[String(m.2).lowercased()] {
            // If month is ahead of refDate by > 2 months, assume previous year
            let refMonth = cal.component(.month, from: refDate)
            let year = (month > refMonth + 2) ? (refYear - 1) : refYear
            if let d = makeDate(year: year, month: month, day: day) {
                return d
            }
        }

        // 3. Initial 20 Nov 2026 bulk-imported cards with opaque hash import_ids (e.g. `gb_4e1b7c93a2d6`):
        // look for earliest historical context date in notes or Agent's take (strictly <= bulk import day).
        if let rawCreated = record?.createdAt, rawCreated.hasPrefix("2026-11-20T14:0") {
            let cutoff = makeDate(year: 2026, month: 11, day: 20) ?? refDate
            let scanLines = combinedText.components(separatedBy: .newlines).prefix(12).joined(separator: "\n")
            var earliest: Date?
            for match in scanLines.matches(of: dayMonthInTextRegex) {
                guard let day = Int(match.1),
                      let month = monthMap[String(match.2).lowercased()] else { continue }
                let year = match.3.flatMap { Int($0) } ?? refYear
                guard let candidate = makeDate(year: year, month: month, day: day),
                      candidate <= cutoff,
                      year >= refYear - 1 else { continue }
                // Skip the "Prepared by TaskBoard Brain, 20 Nov 2026" stamp itself when looking for earlier pickup
                if candidate == cutoff { continue }
                if earliest == nil || candidate < earliest! {
                    earliest = candidate
                }
            }
            if let earliest {
                return earliest
            }
        }

        return fallbackCreated
    }

    static func firstPickedUpLabel(item: TodoItem, record: TaskRecord?) -> String? {
        guard let date = firstPickedUpDate(item: item, record: record) else { return nil }
        return formatDayMonthYear(date)
    }
}

/// Clean geometric TaskBoard brand mark (neutral rounded square with 3 kanban columns).
struct V2TaskBoardLogo: View {
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(V2Theme.primaryFill)
            HStack(alignment: .top, spacing: max(1.5, size * 0.08)) {
                RoundedRectangle(cornerRadius: max(1, size * 0.07), style: .continuous)
                    .fill(V2Theme.primaryForeground)
                    .frame(width: size * 0.16, height: size * 0.50)
                RoundedRectangle(cornerRadius: max(1, size * 0.07), style: .continuous)
                    .fill(V2Theme.primaryForeground.opacity(0.85))
                    .frame(width: size * 0.16, height: size * 0.36)
                RoundedRectangle(cornerRadius: max(1, size * 0.07), style: .continuous)
                    .fill(V2Theme.primaryForeground.opacity(0.65))
                    .frame(width: size * 0.16, height: size * 0.24)
            }
        }
        .frame(width: size, height: size)
    }
}
#endif
