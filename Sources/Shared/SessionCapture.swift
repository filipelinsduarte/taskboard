import CProc
import Foundation

struct SessionProcess: Codable, Sendable {
    let pid: Int32
    let started: Double
    let tty: String

    static func ancestor(tool: SessionTool) -> Self? {
        var pid = getppid()
        for _ in 0..<12 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            var path = [CChar](repeating: 0, count: 4096)
            if path.withUnsafeMutableBytes({ proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }) > 0 {
                let executable = String(cString: path)
                if URL(fileURLWithPath: executable).lastPathComponent == tool.rawValue
                    || (tool == .claude && executable.contains("/.local/share/claude/versions/")) {
                    let device = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR)
                    let name = device.map { String(cString: $0) } ?? ""
                    let tty = name.hasPrefix("ttys") ? name : ""
                    return Self(pid: pid, started: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000,
                                tty: tty)
                }
            }
            pid = Int32(info.pbi_ppid)
        }
        return nil
    }
}

package enum SessionCapture {
    package static let maxPayload = 256 * 1024

    private static func transcriptPosition(_ value: Any?) -> String? {
        guard let path = value as? String, path.hasPrefix("/"), path.utf8.count <= 4096 else { return nil }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects").resolvingSymlinksInPath()
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension == "jsonl",
              url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_ino):\(info.st_size)"
    }

    package static func decode(_ data: Data, tool: SessionTool, taskID: String? = nil) throws -> TaskSessionEvent? {
        try decode(data, tool: tool, taskID: taskID, process: nil)
    }

    package static func processIsRunning(pid: Int32, started: Double) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        let currentStart = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return currentStart == started
    }

    package static func decodeHook(_ data: Data, tool: SessionTool, taskID: String? = nil) throws -> TaskSessionEvent? {
        try decode(data, tool: tool, taskID: taskID, process: SessionProcess.ancestor(tool: tool))
    }

    private static func decode(_ data: Data, tool: SessionTool, taskID: String?,
                               process: SessionProcess?) throws -> TaskSessionEvent? {
        guard data.count <= maxPayload,
              let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (fields["session_id"] ?? fields["thread-id"]) as? String,
              let name = (fields["hook_event_name"] ?? fields["type"]) as? String else {
            throw TaskStoreError.invalid
        }
        let kind: TaskSessionEvent.Kind
        var reason: String?
        switch name {
        case "SessionStart": kind = .started
        case "UserPromptSubmit": kind = .running
        case "PermissionRequest":
            kind = .waiting
            reason = fields["tool_name"] as? String == "AskUserQuestion" ? "Input needed" : "Approval needed"
        case "Notification":
            switch fields["notification_type"] as? String {
            case "permission_prompt": reason = "Approval needed"
            case "elicitation_dialog", "elicitation_url_dialog", "input_request", "agent_needs_input":
                reason = "Input needed"
            case "auth_storage_failure", "credential_storage_failure": reason = "Credential storage failed"
            default: return nil
            }
            kind = .waiting
        case "Interrupt":
            guard tool == .codex else { return nil }
            kind = .interrupted
        case "Stop":
            guard fields["stop_hook_active"] as? Bool != true else { return nil }
            kind = .finished
        case "agent-turn-complete":
            guard tool == .codex else { return nil }
            kind = .finished
        default: return nil
        }
        let cwd = fields["cwd"] as? String
        let turn = (fields["turn_id"] ?? fields["turn-id"] ?? fields["prompt_id"]) as? String
        let request = (fields["tool_use_id"] ?? fields["request_id"] ?? fields["call_id"]) as? String
        let explicit = (fields["event_id"] as? String).map { TaskStore.digest(Data($0.utf8)) }
        var fingerprintInput = data
        if tool == .claude, kind == .running, turn == nil, explicit == nil,
           let position = transcriptPosition(fields["transcript_path"]) {
            fingerprintInput.append(contentsOf: position.utf8)
        }
        let fingerprint = TaskStore.digest(fingerprintInput)
        var event = TaskSessionEvent(eventID: explicit.map { "explicit:\($0)" } ?? fingerprint,
                                     tool: tool, sessionID: id, cwd: cwd, kind: kind, turnID: turn, taskID: taskID)
        event.requestID = request.map { TaskStore.digest(Data($0.utf8)) }
        event.reason = reason
        event.observedAt = (fields["timestamp"] as? String).flatMap(Formatting.dueDate)
        event.process = process
        event.headless = event.process.map { $0.tty.isEmpty }
        return event
    }
}

package struct TaskSessionLink: Sendable {
    package let taskID: String
    package let tool: SessionTool
    package let sessionID: String
    package let cwd: String?
    package let tty: String?
    package let pid: Int32?
    package let started: Double?

    package var isLive: Bool {
        guard let pid, let started, let tty, !tty.isEmpty else { return false }
        return SessionCapture.processIsRunning(pid: pid, started: started)
    }

    package func matches(tty: String, pid: Int32, started: Date) -> Bool {
        self.tty == tty && self.pid == pid && self.started == started.timeIntervalSince1970
    }
}
