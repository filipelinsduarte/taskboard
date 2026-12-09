import Foundation

package enum Formatting {
    package static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    package static func gigabytes(_ bytes: UInt64, compact: Bool = false) -> String {
        let value = Double(bytes) / 1_000_000_000
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 1
        let digits = formatter.string(from: NSNumber(value: value)) ?? String(format: "%.1f", value)
        return digits + (compact ? "G" : " GB")
    }

    package static func runtime(since start: Date, now: Date = Date()) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(start))) / 60
        if minutes >= 1440 { return "\(minutes / 1440)d" }
        if minutes >= 60 {
            let remainder = minutes % 60
            return "\(minutes / 60)h" + (remainder == 0 ? "" : " \(remainder)m")
        }
        return "\(minutes)m"
    }

    package static func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    package static func title(_ text: String?, limit: Int = 120) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    package struct TimestampParser {
        private let fractional = ISO8601DateFormatter()
        private let wholeSeconds = ISO8601DateFormatter()

        package init() {
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            wholeSeconds.formatOptions = [.withInternetDateTime]
        }

        package func parse(_ value: String) -> Date? {
            fractional.date(from: value) ?? wholeSeconds.date(from: value)
        }
    }

    package static func dueDate(_ value: String) -> Date? {
        if let date = TimestampParser().parse(value) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.isLenient = false
        let formats = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            "yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSS",
            "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"
        ]
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    package static func dueLabel(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let seconds = date.timeIntervalSince(now)
        if seconds >= 0 && seconds < 3600 { return "in \(Int(ceil(seconds / 60)))m" }
        if calendar.isDateInTomorrow(date) { return "tomorrow" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return formatter.string(from: date)
    }
}
