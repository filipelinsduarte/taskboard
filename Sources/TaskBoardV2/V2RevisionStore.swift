#if os(macOS)
import Darwin
import Foundation
import Observation

struct V2RevisionState: Codable, Equatable, Sendable {
    var lastRequestAt: Date?
    var lastReplyAt: Date?

    var isRevisionRequested: Bool {
        guard let req = lastRequestAt else { return false }
        return req > (lastReplyAt ?? .distantPast)
    }
}

/// Persists local revision request/reply timestamps per Notion pageID atomically at
/// ~/Library/Application Support/TaskOS/taskboard-v2-revisions.json.
@MainActor
@Observable
final class V2RevisionStore {
    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "dev.taskboard.app.revisions.io", qos: .utility)
    private(set) var entries: [String: V2RevisionState] = [:]
    private(set) var version: Int = 0

    init(fileURL: URL = V2RevisionStore.defaultFileURL) {
        self.fileURL = fileURL
        load()
    }

    nonisolated static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/taskboard-v2-revisions.json")
    }

    static func normalizeKey(_ pageID: String) -> String {
        pageID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func isRevisionRequested(for pageID: String?) -> Bool {
        guard let pageID, !pageID.isEmpty else { return false }
        return entries[Self.normalizeKey(pageID)]?.isRevisionRequested == true
    }

    func state(for pageID: String?) -> V2RevisionState? {
        guard let pageID, !pageID.isEmpty else { return nil }
        return entries[Self.normalizeKey(pageID)]
    }

    func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: V2RevisionState].self, from: data) {
            var normalized: [String: V2RevisionState] = [:]
            for (key, value) in decoded {
                normalized[Self.normalizeKey(key)] = value
            }
            entries = normalized
        }
    }

    func recordRequest(pageID: String, at date: Date = Date()) {
        let key = Self.normalizeKey(pageID)
        var current = entries[key] ?? V2RevisionState()
        let minimum = (current.lastReplyAt ?? .distantPast).addingTimeInterval(1)
        current.lastRequestAt = max(date, minimum)
        entries[key] = current
        version += 1
        saveAtomically()
    }

    func syncFromThread(pageID: String, messages: [V2RevisionMessage]) {
        guard !messages.isEmpty else { return }
        let key = Self.normalizeKey(pageID)
        var current = entries[key] ?? V2RevisionState()

        let requests = messages.filter { $0.role == .request }
        let replies = messages.filter { $0.role == .agentReply }

        var latestReq = requests.compactMap(\.date).max()
        var latestRep = replies.compactMap(\.date).max()

        // Ensure ordering matches the final entry in the thread even if timestamps share the same minute.
        if let last = messages.last {
            switch last.role {
            case .request:
                let reqDate = latestReq ?? Date()
                if let rep = latestRep, reqDate <= rep {
                    latestReq = rep.addingTimeInterval(1)
                } else {
                    latestReq = reqDate
                }
            case .agentReply:
                let repDate = latestRep ?? Date()
                if let req = latestReq, repDate < req {
                    latestRep = req
                } else {
                    latestRep = repDate
                }
            case .decision:
                // A Send or Discard decision resolves any pending revision badge.
                let decDate = last.date ?? Date()
                if let req = latestReq, decDate >= req {
                    latestRep = max(latestRep ?? .distantPast, decDate)
                }
            }
        }

        // Preserve any very recent local request timestamp if Notion hasn't caught up yet (within 30 s)
        if let existingReq = current.lastRequestAt,
           let parsedReq = latestReq,
           existingReq > parsedReq,
           Date().timeIntervalSince(existingReq) < 30,
           (latestRep ?? .distantPast) < existingReq {
            latestReq = existingReq
        }

        current.lastRequestAt = latestReq ?? current.lastRequestAt
        current.lastReplyAt = latestRep ?? current.lastReplyAt

        if entries[key] != current {
            entries[key] = current
            version += 1
            saveAtomically()
        }
    }

    private func saveAtomically() {
        let snapshot = entries
        let targetURL = fileURL
        ioQueue.async {
            let directory = targetURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(snapshot)

                let tempURL = directory.appendingPathComponent(".taskboard-v2-revisions.\(UUID().uuidString).tmp")
                if FileManager.default.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) {
                    if rename(tempURL.path, targetURL.path) != 0 {
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                }
            } catch {
                // Non-fatal: keep in-memory state even if disk write fails.
            }
        }
    }
}
#endif
