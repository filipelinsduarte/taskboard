import Foundation

package enum TaskBannerPolicy {
    package static func dueKey(taskID: String, due: String) -> String { "due:\(taskID):\(due)" }

    package static func activationKey(taskID: String, revision: String) -> String { "active:\(taskID):\(revision)" }

    package static func notificationID(_ keys: [String]) -> String {
        "taskos:" + TaskStore.digest(Data(keys.sorted().joined(separator: "\n").utf8))
    }

    package static func quiet(at date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 22 || hour < 8
    }

    package static func dueStart(_ due: String, calendar: Calendar = .current) -> Date? {
        if due.count != 10 { return Formatting.dueDate(due)?.addingTimeInterval(-3600) }
        let parts = due.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 9))
    }
}
