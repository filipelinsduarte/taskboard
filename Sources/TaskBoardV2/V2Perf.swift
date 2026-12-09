#if os(macOS)
import Foundation
import os
import os.signpost

/// Lightweight performance instrumentation using os_signpost plus optional file logging
/// to ~/Library/Logs/TaskBoardV2/perf.log when env var or UserDefaults "taskBoardV2PerfLog" is true.
final class V2Perf: @unchecked Sendable {
    static let shared = V2Perf()

    struct TimingEntry: Sendable {
        let timestamp: Date
        let event: String
        let ms: Double
        let detail: String?
    }

    struct Token: Sendable {
        let name: StaticString
        let event: String
        let signpostID: OSSignpostID
        let startNanos: UInt64
    }

    private struct State {
        var entries: [TimingEntry] = []
        var recordedLaunchRender = false
        var bodyBuildCounts: [String: Int] = [:]
        var pendingDetailOpen: (taskID: String, startNanos: UInt64)?
        var cacheHits: [String: Int] = [:]
        var cacheMisses: [String: Int] = [:]
    }

    private let log = OSLog(subsystem: "dev.taskboard.app", category: "perf")
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let fileQueue = DispatchQueue(label: "dev.taskboard.app.perf.log", qos: .utility)
    private let launchNanos: UInt64 = DispatchTime.now().uptimeNanoseconds
    private let maxEntries = 100

    private init() {}

    static var isFileLoggingEnabled: Bool {
        if let env = ProcessInfo.processInfo.environment["taskBoardV2PerfLog"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           ["1", "true", "yes", "on"].contains(env) {
            return true
        }
        return UserDefaults.standard.bool(forKey: "taskBoardV2PerfLog")
    }

    static var logFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/TaskBoardV2/perf.log")
    }

    func begin(_ name: StaticString, event: String) -> Token {
        let signpostID = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: signpostID, "%{public}s", event)
        return Token(
            name: name,
            event: event,
            signpostID: signpostID,
            startNanos: DispatchTime.now().uptimeNanoseconds
        )
    }

    @discardableResult
    func end(_ token: Token, detail: String? = nil) -> Double {
        let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- token.startNanos
        let ms = Double(elapsedNanos) / 1_000_000.0
        os_signpost(
            .end,
            log: log,
            name: token.name,
            signpostID: token.signpostID,
            "%{public}s %.2fms",
            token.event,
            ms
        )
        record(event: token.event, ms: ms, detail: detail)
        return ms
    }

    func measure<T>(_ name: StaticString, event: String, detail: String? = nil, _ work: () throws -> T) rethrows -> T {
        let token = begin(name, event: event)
        defer { _ = end(token, detail: detail) }
        return try work()
    }

    func record(event: String, ms: Double, detail: String? = nil) {
        let entry = TimingEntry(timestamp: Date(), event: event, ms: ms, detail: detail)
        lock.withLock { state in
            state.entries.append(entry)
            if state.entries.count > maxEntries {
                state.entries.removeFirst(state.entries.count - maxEntries)
            }
        }
        if Self.isFileLoggingEnabled {
            let line = String(format: "%@ %.2f\n", event, ms)
            appendLogLine(line)
        }
    }

    func markFirstBoardRenderIfNeeded() {
        let elapsed: Double? = lock.withLock { state in
            guard !state.recordedLaunchRender else { return nil }
            state.recordedLaunchRender = true
            let nanos = DispatchTime.now().uptimeNanoseconds &- launchNanos
            return Double(nanos) / 1_000_000.0
        }
        if let ms = elapsed {
            os_signpost(.event, log: log, name: "LaunchToFirstRender", "%.2fms", ms)
            record(event: "app.launch_to_first_render", ms: ms)
        }
    }

    func startDetailOpen(taskID: String) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.withLock { state in
            state.pendingDetailOpen = (taskID: taskID, startNanos: now)
        }
    }

    func markDetailContentShown(taskID: String) {
        let elapsed: Double? = lock.withLock { state in
            guard let pending = state.pendingDetailOpen, pending.taskID == taskID else { return nil }
            state.pendingDetailOpen = nil
            let nanos = DispatchTime.now().uptimeNanoseconds &- pending.startNanos
            return Double(nanos) / 1_000_000.0
        }
        if let ms = elapsed {
            os_signpost(.event, log: log, name: "DetailOpen", "%.2fms", ms)
            record(event: "detail.open", ms: ms, detail: String(taskID.prefix(12)))
        }
    }

    func incrementBodyBuild(_ viewName: String) {
        lock.withLock { state in
            state.bodyBuildCounts[viewName, default: 0] += 1
        }
    }

    func recordCache(name: String, hit: Bool) {
        lock.withLock { state in
            if hit {
                state.cacheHits[name, default: 0] += 1
            } else {
                state.cacheMisses[name, default: 0] += 1
            }
        }
    }

    func summaryText() -> String {
        let snapshot = lock.withLock { $0 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"

        var lines: [String] = []
        lines.append("TaskBoard v2 Performance Summary (last \(snapshot.entries.count) timings)")
        lines.append("File logging enabled: \(Self.isFileLoggingEnabled ? "yes" : "no")")

        if !snapshot.bodyBuildCounts.isEmpty {
            let counts = snapshot.bodyBuildCounts
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            lines.append("Body builds: \(counts)")
        }

        let cacheNames = Set(snapshot.cacheHits.keys).union(snapshot.cacheMisses.keys).sorted()
        if !cacheNames.isEmpty {
            let parts = cacheNames.map { name -> String in
                let hits = snapshot.cacheHits[name] ?? 0
                let misses = snapshot.cacheMisses[name] ?? 0
                return "\(name) \(hits)h/\(misses)m"
            }
            lines.append("Caches: \(parts.joined(separator: ", "))")
        }

        lines.append("")
        if snapshot.entries.isEmpty {
            lines.append("(No timings recorded yet)")
        } else {
            for entry in snapshot.entries {
                let ts = formatter.string(from: entry.timestamp)
                let suffix = entry.detail.map { " (\($0))" } ?? ""
                lines.append(String(format: "[%@] %-30@ %7.2f ms%@", ts, entry.event as NSString, entry.ms, suffix))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func appendLogLine(_ line: String) {
        fileQueue.async {
            let url = Self.logFileURL
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
#endif
