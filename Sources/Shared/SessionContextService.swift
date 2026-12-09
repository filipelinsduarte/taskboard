import Foundation

// AppModel confines enrichment, its caches, and its formatters to the sampling queue.
package final class SessionContextService: @unchecked Sendable {
    private struct Log {
        var cwd: String?
        var summary: String?
        var customTitle: String?
        var threadID: String?
        var startedAt: Date?
        var isSubagent = false
        var recentPrompt: String?
        var lastActivity: Date?
        var claudeWaiting = false
        var codexComplete = false
    }

    private struct FileStamp: Equatable {
        let modified: Date
        let size: UInt64
        let inode: UInt64
    }

    private struct CachedLog {
        let stamp: FileStamp
        let log: Log
        let completeLines: Log
        let offset: UInt64
    }

    private let startWindow: TimeInterval = 60
    private let files = FileManager.default
    private let timestamps = Formatting.TimestampParser()
    private let home: URL
    private let claudeRoot: URL
    private let codexRoot: URL
    private var claudeCache: [URL: CachedLog] = [:]
    private var codexCache: [URL: CachedLog] = [:]

    package init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        claudeRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
        codexRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    package func enrich(_ sessions: [TerminalSession], now: Date = Date()) -> [TerminalSession] {
        let agents = sessions.flatMap(\.agents)
        var codexStarts: [String: [Date]] = [:]
        for agent in agents where agent.agent == .codex {
            if let cwd = normalized(agent.cwd) {
                codexStarts[cwd, default: []].append(agent.startedAt)
            }
        }
        let codexLogs = codexStarts.isEmpty ? [:] : indexCodex(starts: codexStarts, now: now)
        let codexTitles = codexLogs.isEmpty ? [:] : readCodexTitles()
        let claudeDirectories = Dictionary(grouping: agents.filter { $0.agent == .claude }, by: \.cwd)
        var selectedClaudeLogs: Set<URL> = []
        let enriched = sessions.map { session in
            var session = session
            session.agents = session.agents.map { agent in
                var agent = agent
                switch agent.agent {
                case .claude:
                    let peers = claudeDirectories[agent.cwd, default: []]
                    let earliest = peers.count > 1 ? peers.map(\.startedAt).min() : nil
                    let urls = claudeLogs(cwd: agent.cwd, since: earliest?.addingTimeInterval(-startWindow))
                    let logs = urls.compactMap { url in
                        selectedClaudeLogs.insert(url)
                        return load(url, agent: .claude)
                    }
                    if let file = closestLog(to: agent.startedAt, in: logs, allowNewest: peers.count == 1) {
                        let log = file.log
                        agent.title = log.customTitle ?? log.summary ?? log.recentPrompt
                        agent.lastActivity = log.lastActivity ?? file.stamp.modified
                        agent.isWaiting = log.claudeWaiting
                    }
                case .codex:
                    if let cwd = normalized(agent.cwd),
                       let file = closestLog(to: agent.startedAt, in: codexLogs[cwd, default: []],
                                             allowNewest: codexStarts[cwd]?.count == 1) {
                        let indexedTitle = file.log.threadID.flatMap { codexTitles[$0] }
                        agent.title = file.log.customTitle ?? file.log.recentPrompt ?? indexedTitle
                        agent.lastActivity = file.log.lastActivity ?? file.stamp.modified
                        agent.isWaiting = file.log.codexComplete && agent.inForeground
                    }
                default: break
                }
                if agent.title == nil, !agent.cwd.isEmpty, agent.agent == .claude || agent.agent == .codex {
                    let cwd = normalized(agent.cwd) ?? agent.cwd
                    agent.title = (cwd as NSString).lastPathComponent
                }
                return agent
            }
            return session
        }
        claudeCache = claudeCache.filter { selectedClaudeLogs.contains($0.key) }
        return enriched
    }

    private func closestLog(to start: Date, in logs: [CachedLog], allowNewest: Bool) -> CachedLog? {
        // A newly created terminal thread can be logged a few seconds after its process starts.
        // A resumed thread may have no matching creation time. Use the newest log
        // only when there is a single process for this directory.
        let closest = logs.filter { $0.log.startedAt != nil }.min {
            abs(($0.log.startedAt ?? .distantPast).timeIntervalSince(start))
                < abs(($1.log.startedAt ?? .distantPast).timeIntervalSince(start))
        }
        if let closest, let created = closest.log.startedAt, abs(created.timeIntervalSince(start)) <= startWindow {
            return closest
        }
        return allowNewest ? logs.first : nil
    }

    private func claudeLogs(cwd: String, since: Date?) -> [URL] {
        guard !cwd.isEmpty else { return [] }
        let encoded = cwd.replacingOccurrences(of: "/", with: "-")
        guard let root = contained(claudeRoot) else { return [] }
        let exact = root.appendingPathComponent(encoded, isDirectory: true)
        let directory: URL
        if isDirectory(exact), let safe = contained(exact) {
            directory = safe
        } else {
            let entries = (try? files.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )) ?? []
            let suffix = "-" + cwd.split(separator: "/").suffix(2).joined(separator: "-")
            let matches = entries.filter {
                let name = $0.lastPathComponent
                return (name.hasSuffix(encoded) || name.hasSuffix(suffix))
                    && isDirectory($0) && contained($0) != nil
            }
            guard matches.count == 1, let match = matches.first, let safe = contained(match) else {
                return []
            }
            directory = safe
        }

        let entries = (try? files.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )) ?? []
        let candidates = entries.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == "jsonl", let url = contained(url), let stamp = stamp(for: url) else {
                return nil
            }
            return (url, stamp.modified)
        }.sorted {
            $0.1 == $1.1 ? $0.0.path < $1.0.path : $0.1 > $1.1
        }
        guard let newest = candidates.first else { return [] }
        guard let since else { return [newest.0] }
        return [newest.0] + candidates.dropFirst().filter { $0.1 >= since }.map(\.0)
    }

    private func indexCodex(starts: [String: [Date]], now: Date) -> [String: [CachedLog]] {
        guard let root = contained(codexRoot),
              let entries = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { return [:] }
        let cutoff = now.addingTimeInterval(-14 * 24 * 3600)
        var candidates: [(url: URL, stamp: FileStamp)] = []
        for case let candidate as URL in entries {
            let name = candidate.lastPathComponent
            guard name.hasPrefix("rollout-"), candidate.pathExtension == "jsonl",
                  let url = contained(candidate), let stamp = stamp(for: url) else { continue }
            let cachedCWD = codexCache[url]?.log.cwd
            if stamp.modified >= cutoff || cachedCWD.flatMap({ starts[$0] }) != nil {
                candidates.append((url, stamp))
            }
        }
        candidates.sort {
            if $0.stamp.modified == $1.stamp.modified { return $0.url.path < $1.url.path }
            return $0.stamp.modified > $1.stamp.modified
        }
        var found: [String: [CachedLog]] = [:]
        var retained: Set<URL> = []
        var remaining = starts
        for (url, stamp) in candidates {
            let file = load(url, agent: .codex, stamp: stamp) { log in
                guard !log.isSubagent else { return false }
                guard let cwd = log.cwd else { return true }
                guard let times = remaining[cwd] else { return false }
                guard found[cwd] != nil, let created = log.startedAt else { return true }
                return times.contains { abs(created.timeIntervalSince($0)) <= startWindow }
            }
            guard let file, let cwd = file.log.cwd else { continue }
            found[cwd, default: []].append(file)
            retained.insert(url)
            // A near-exact launch match needs no search through older rollouts.
            if let created = file.log.startedAt, var times = remaining[cwd],
               let index = times.indices.min(by: {
                   abs(created.timeIntervalSince(times[$0])) < abs(created.timeIntervalSince(times[$1]))
               }), abs(created.timeIntervalSince(times[index])) <= 3 {
                times.remove(at: index)
                remaining[cwd] = times.isEmpty ? nil : times
                if remaining.isEmpty { break }
            }
        }
        codexCache = codexCache.filter { retained.contains($0.key) }
        return found
    }

    private func contained(_ url: URL) -> URL? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return resolved.path.hasPrefix(home.path + "/") ? resolved : nil
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func stamp(for url: URL) -> FileStamp? {
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return FileStamp(modified: modified, size: size.uint64Value, inode: inode.uint64Value)
    }

    private func load(
        _ url: URL, agent: SessionAgent, stamp knownStamp: FileStamp? = nil,
        accepts: (Log) -> Bool = { _ in true }
    ) -> CachedLog? {
        guard let stamp = knownStamp ?? stamp(for: url) else { return nil }
        let previous = agent == .claude ? claudeCache[url] : codexCache[url]
        if let previous, previous.stamp == stamp { return accepts(previous.log) ? previous : nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var log = Log()
        var offset: UInt64 = 0
        if let previous, stamp.inode == previous.stamp.inode, stamp.size > previous.stamp.size {
            log = previous.completeLines
            offset = previous.offset
        }

        var pending = Data()
        var remaining = stamp.size - offset
        do {
            try handle.seek(toOffset: offset)
            while remaining > 0,
                  let chunk = try handle.read(upToCount: Int(min(remaining, 65_536))), !chunk.isEmpty {
                remaining -= UInt64(chunk.count)
                pending.append(chunk)
                var start = pending.startIndex
                while let end = pending[start...].firstIndex(of: 10) {
                    consume(pending[start..<end], agent: agent, log: &log)
                    if !accepts(log) { return nil }
                    start = end + 1
                }
                offset += UInt64(start - pending.startIndex)
                pending.removeSubrange(pending.startIndex..<start)
            }
        } catch { return nil }
        guard remaining == 0 else { return nil }
        var includingTail = log
        if !pending.isEmpty { consume(pending, agent: agent, log: &includingTail) }
        guard accepts(includingTail) else { return nil }
        let result = CachedLog(stamp: stamp, log: includingTail, completeLines: log, offset: offset)
        if agent == .claude { claudeCache[url] = result }
        else { codexCache[url] = result }
        return result
    }

    private func consume(_ line: Data, agent: SessionAgent, log: inout Log) {
        guard !line.isEmpty, let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = record["type"] as? String else { return }
        if let timestamp = record["timestamp"] as? String, let date = timestamps.parse(timestamp) {
            if log.startedAt == nil { log.startedAt = date }
            log.lastActivity = log.lastActivity.map { max($0, date) } ?? date
        }
        if agent == .claude { consumeClaude(record, type: type, log: &log) }
        else { consumeCodex(record, type: type, log: &log) }
    }

    private func consumeClaude(_ record: [String: Any], type: String, log: inout Log) {
        let message = record["message"] as? [String: Any]
        switch type {
        case "custom-title":
            if let title = sessionTitle(record["customTitle"] as? String) { log.customTitle = title }
        case "summary", "ai-title":
            let field = type == "summary" ? "summary" : "aiTitle"
            if let title = sessionTitle(record[field] as? String) { log.summary = title }
        case "last-prompt":
            if let prompt = sessionTitle(record["lastPrompt"] as? String) { log.recentPrompt = prompt }
        case "user":
            guard message?["role"] as? String == "user",
                  record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true else { return }
            let content = message?["content"]
            if let blocks = content as? [[String: Any]],
               blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return }
            guard let prompt = text(content, blockType: "text") else { return }
            if let title = sessionTitle(prompt) { log.recentPrompt = title }
            if !isInstruction(prompt) { log.claudeWaiting = false }
        case "assistant":
            guard let content = message?["content"] as? [[String: Any]] else { return }
            let meaningful = content.compactMap { $0["type"] as? String }.last {
                $0 == "text" || $0 == "tool_use"
            }
            if let meaningful { log.claudeWaiting = meaningful == "text" }
        default: break
        }
    }

    private func consumeCodex(_ record: [String: Any], type: String, log: inout Log) {
        guard let payload = record["payload"] as? [String: Any] else { return }
        if type == "session_meta" {
            log.threadID = payload["id"] as? String
            log.customTitle = sessionTitle(payload["title"] as? String)
            if let timestamp = payload["timestamp"] as? String {
                log.startedAt = timestamps.parse(timestamp) ?? log.startedAt
            }
            let source = payload["source"] as? [String: Any]
            log.isSubagent = source?["subagent"] != nil || payload["parent_thread_id"] is String
        }
        if log.cwd == nil {
            let state = payload["state"] as? [String: Any]
            let environments = state?["environments"] as? [String: Any]
            let entries = environments?["environments"] as? [String: Any]
            let local = entries?["local"] as? [String: Any]
            let thread = payload["thread_settings"] as? [String: Any]
            let item = payload["item"] as? [String: Any]
            let candidates = [
                type == "session_meta" || type == "turn_context" ? payload["cwd"] : nil,
                local?["cwd"], thread?["cwd"], item?["cwd"]
            ]
            log.cwd = candidates.compactMap { ($0 as? String).flatMap(normalized) }.first
        }
        if type == "response_item",
           payload["type"] as? String == "message", payload["role"] as? String == "user",
           let prompt = sessionTitle(text(payload["content"], blockType: "input_text")) {
            log.recentPrompt = prompt
        }
        if type == "event_msg", let event = payload["type"] as? String {
            log.codexComplete = event == "task_complete"
        }
    }

    private func readCodexTitles() -> [String: String] {
        guard let url = contained(codexRoot.deletingLastPathComponent().appendingPathComponent("session_index.jsonl")),
              let index = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var titles: [String: String] = [:]
        for line in index.split(whereSeparator: \.isNewline) {
            guard let record = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let id = record["id"] as? String,
                  let title = sessionTitle(record["thread_name"] as? String) else { continue }
            titles[id] = title
        }
        return titles
    }

    private func isInstruction(_ text: String) -> Bool {
        let start = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100).lowercased()
        let prefixes = [
            "# agents.md", "agents.md", "<environment_context", "<user_instructions", "<instructions>",
            "<system-reminder", "<developer", "<local-command", "<command-name>",
            "hey there! get this up and running", ">>> parent turn", ">>> approval request"
        ]
        return prefixes.contains(where: { start.hasPrefix($0) })
    }

    private func sessionTitle(_ text: String?) -> String? {
        guard let text, text.utf8.count <= 2_000, !isInstruction(text) else { return nil }
        let acknowledgments = ["great, this is it", "great, thanks", "thanks", "thank you"]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let phrase = trimmed.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if acknowledgments.contains(phrase) { continue }
            guard !isInstruction(trimmed) else { return nil }
            return Formatting.title(trimmed, limit: 60)
        }
        return nil
    }

    private func text(_ content: Any?, blockType: String) -> String? {
        if let string = content as? String { return string }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let pieces = blocks.compactMap { block in
            block["type"] as? String == blockType ? block["text"] as? String : nil
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
    }

    private func normalized(_ cwd: String) -> String? {
        let path: String
        if cwd.hasPrefix("file://") {
            guard let url = URL(string: cwd), url.isFileURL else { return nil }
            path = url.path
        } else {
            path = cwd
        }
        guard path.hasPrefix("/") else { return nil }
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        if standard == "/private/tmp" || standard.hasPrefix("/private/tmp/") {
            return String(standard.dropFirst("/private".count))
        }
        return standard
    }
}
