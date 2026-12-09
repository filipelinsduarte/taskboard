package struct ProcessSnapshot: Sendable {
    package var sessions: [TerminalSession]
    package let liveAgentIDs: Set<String>
}

#if os(macOS)
import CProc
import Darwin
import Foundation

// AppModel confines snapshots and their directory cache to the sampling queue.
package final class ProcessService: @unchecked Sendable {
    private struct ProcessInfo {
        let pid: pid_t
        let parent: pid_t
        let name: String
        let executable: String
        let agent: SessionAgent?
        let tty: UInt32
        let group: UInt32
        let foregroundGroup: UInt32
        let startSeconds: UInt64
        let startMicroseconds: UInt64

        var startedAt: Date {
            Date(timeIntervalSince1970: Double(startSeconds) + Double(startMicroseconds) / 1_000_000)
        }

        var identity: String { "\(pid):\(startSeconds):\(startMicroseconds)" }
        var hasTTY: Bool { tty != 0 && tty != UInt32.max }
        var basename: String { executable.split(separator: "/").last.map(String.init) ?? name }
        var isForeground: Bool { hasTTY && foregroundGroup != 0 && group == foregroundGroup }

        var host: String? {
            let path = executable.lowercased()
            let name = name.lowercased()
            if path.contains("/terminal.app/") || name == "terminal" { return "Terminal" }
            if path.contains("/iterm.app/") || path.contains("/iterm2.app/")
                || name == "iterm2" || name == "itermserver"
                || path.contains("/application support/iterm2/itermserver-") { return "iTerm" }
            if path.contains("/ghostty.app/") || name == "ghostty" { return "Ghostty" }
            if path.contains("/warp.app/") || name == "warp" { return "Warp" }
            if path.contains("/cursor.app/") || name == "cursor"
                || name.hasPrefix("cursor helper") { return "Cursor" }
            if path.contains("/visual studio code.app/") || path.contains("/visual studio code - insiders.app/")
                || name == "code" || name.hasPrefix("code helper") { return "VS Code" }
            return nil
        }
    }

    private static let knownHostIDs = [
        "Terminal": TerminalFocusScript.terminalID, "iTerm": TerminalFocusScript.iTermID,
        "Ghostty": "com.mitchellh.ghostty", "Warp": "dev.warp.Warp-Stable",
        "Cursor": "com.todesktop.230313mzl4w4u92", "VS Code": "com.microsoft.VSCode"
    ]

    private func appBundle(for process: ProcessInfo) -> Bundle? {
        let path = process.executable as NSString
        let appSuffix = path.range(of: ".app/", options: .caseInsensitive)
        guard appSuffix.location != NSNotFound else { return nil }
        return Bundle(path: path.substring(to: NSMaxRange(appSuffix) - 1))
    }

    private let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "tcsh", "ksh", "nu", "pwsh", "csh"]
    private var fallbackDirectories: [String: (path: String?, nextAttempt: Date)] = [:]

    package init() {}

    // Nil marks a failed process snapshot so consumers can retain their previous state.
    package func snapshot() -> ProcessSnapshot? {
        guard let pids = listPIDs() else { return nil }
        var processes: [pid_t: ProcessInfo] = [:]
        for pid in pids where pid > 0 {
            if let process = readProcess(pid) { processes[pid] = process }
        }
        guard !processes.isEmpty else { return nil }
        let live = Set(processes.values.map(\.identity))
        fallbackDirectories = fallbackDirectories.filter { live.contains($0.key) }

        let groups = Dictionary(grouping: processes.values.filter(\.hasTTY), by: \.tty)
        let children = Dictionary(grouping: processes.values, by: \.parent)

        func lineage(_ process: ProcessInfo) -> [ProcessInfo] {
            var chain = [process]
            var seen: Set<pid_t> = [process.pid]
            var parent = process.parent
            while parent > 0, seen.insert(parent).inserted {
                if let ancestor = processes[parent] {
                    chain.append(ancestor)
                    parent = ancestor.parent
                } else {
                    // Privileged intermediaries such as login may expose only short BSD info.
                    guard let next = parentPID(of: parent) else { break }
                    parent = next
                }
            }
            return chain
        }

        let sessions = groups.compactMap { tty, members -> TerminalSession? in
            let chains = Dictionary(uniqueKeysWithValues: members.map { ($0.pid, lineage($0)) })
            let shellCandidates = members.filter { shells.contains($0.name) || shells.contains($0.basename) }
            let rootOrder = members.sorted {
                let lhs = chains[$0.pid]?.count ?? 0
                let rhs = chains[$1.pid]?.count ?? 0
                return lhs == rhs ? $0.pid < $1.pid : lhs < rhs
            }
            func hostDistance(_ process: ProcessInfo) -> Int {
                chains[process.pid]?.firstIndex { $0.host != nil } ?? Int.max
            }
            let shell = shellCandidates.min {
                let lhs = hostDistance($0)
                let rhs = hostDistance($1)
                if lhs != rhs { return lhs < rhs }
                let lhsDepth = chains[$0.pid]?.count ?? 0
                let rhsDepth = chains[$1.pid]?.count ?? 0
                return lhsDepth == rhsDepth ? $0.pid < $1.pid : lhsDepth < rhsDepth
            }
            let hostProcess = shell.flatMap { chains[$0.pid]?.first { $0.host != nil } }
                ?? rootOrder.lazy.compactMap { chains[$0.pid]?.first { $0.host != nil } }.first
            guard hostProcess != nil || shell != nil, let root = shell ?? rootOrder.first else { return nil }
            let bundle = hostProcess.flatMap(appBundle(for:))
                ?? (hostProcess == nil ? chains[root.pid]?.lazy.compactMap(appBundle(for:)).first : nil)
            let host = hostProcess?.host ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            let bundleID = bundle?.bundleIdentifier ?? host.flatMap { Self.knownHostIDs[$0] }

            let foreground = members.filter { $0.pid != root.pid && $0.isForeground }.max {
                let lhs = chains[$0.pid]?.count ?? 0
                let rhs = chains[$1.pid]?.count ?? 0
                return lhs == rhs ? $0.pid < $1.pid : lhs < rhs
            }
            let displayed = foreground ?? root
            let directory = cwd(of: root) ?? (foreground.flatMap { cwd(of: $0) } ?? "")
            var queue = members
            var visited = Set(members.map(\.pid))
            var index = 0
            while index < queue.count {
                let process = queue[index]
                index += 1
                for child in children[process.pid] ?? [] where !child.hasTTY || child.tty == tty {
                    if visited.insert(child.pid).inserted { queue.append(child) }
                }
            }
            let orderedAgents = queue.filter { $0.agent != nil }.sorted {
                if $0.isForeground != $1.isForeground { return $0.isForeground }
                return $0.startedAt == $1.startedAt ? $0.pid < $1.pid : $0.startedAt < $1.startedAt
            }
            let agents = orderedAgents.compactMap { process -> AgentSession? in
                guard let agent = process.agent else { return nil }
                return AgentSession(
                    id: process.identity, agent: agent, startedAt: process.startedAt,
                    cwd: cwd(of: process) ?? directory, inForeground: process.isForeground,
                    agentName: agent == .claude || agent == .codex ? selectedAgent(pid: process.pid) : nil
                )
            }
            return TerminalSession(
                id: tty, host: host ?? "Shell", tty: ttyName(tty), cwd: directory,
                command: displayed.basename,
                isIdle: shell != nil && foreground == nil && root.isForeground,
                startedAt: root.startedAt, agents: agents, hostBundleID: bundleID
            )
        }.sorted {
            if $0.agents.isEmpty != $1.agents.isEmpty { return !$0.agents.isEmpty }
            return $0.tty == $1.tty ? $0.id < $1.id : $0.tty < $1.tty
        }
        let liveAgentIDs = Set(processes.values.filter { $0.agent != nil }.map(\.identity))
        return ProcessSnapshot(sessions: sessions, liveAgentIDs: liveAgentIDs)
    }

    private func listPIDs() -> [pid_t]? {
        let expectedBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard expectedBytes > 0 else { return nil }
        let stride = MemoryLayout<pid_t>.stride
        var slots = Int(expectedBytes) / stride + 64
        for _ in 0..<3 {
            var pids = [pid_t](repeating: 0, count: slots)
            let written = pids.withUnsafeMutableBytes {
                proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count))
            }
            guard written > 0, Int(written).isMultiple(of: stride) else { return nil }
            if Int(written) < slots * stride { return Array(pids.prefix(Int(written) / stride)) }
            slots *= 2
        }
        return nil
    }

    private func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }

    private func readProcess(_ pid: pid_t) -> ProcessInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != UInt32(SZOMB) else { return nil }

        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = buffer.withUnsafeMutableBytes {
            proc_pidpath(pid, $0.baseAddress, UInt32($0.count))
        }
        let path = length > 0 ? decodeCString(buffer) : ""
        let registeredName = withUnsafeBytes(of: &info.pbi_name) { decodeCString($0) }
        let name = registeredName.isEmpty
            ? withUnsafeBytes(of: &info.pbi_comm) { decodeCString($0) }
            : registeredName
        let hasTTY = info.e_tdev != 0 && info.e_tdev != UInt32.max
        var agent = SessionAgent.detect(name: name, executable: path)
        let interpreter = (path as NSString).lastPathComponent
        if agent == nil, hasTTY, interpreter == "node" || interpreter.hasPrefix("python") {
            let script = interpretedScript(pid: pid)
            agent = SessionAgent.detect(name: name, executable: path, script: script)
        }
        return ProcessInfo(
            pid: pid_t(bitPattern: info.pbi_pid), parent: pid_t(bitPattern: info.pbi_ppid),
            name: name, executable: path, agent: agent, tty: info.e_tdev, group: info.pbi_pgid,
            foregroundGroup: info.e_tpgid, startSeconds: info.pbi_start_tvsec,
            startMicroseconds: info.pbi_start_tvusec
        )
    }

    private func interpretedScript(pid: pid_t) -> String? {
        guard let script = processArguments(pid: pid).dropFirst().first, !script.hasPrefix("-") else { return nil }
        return script
    }

    private func selectedAgent(pid: pid_t) -> String? {
        let arguments = processArguments(pid: pid)
        for (index, argument) in arguments.enumerated() {
            if argument == "--" { break }
            if argument == "--agent" { return arguments.dropFirst(index + 1).first }
            if argument.hasPrefix("--agent=") { return String(argument.dropFirst("--agent=".count)) }
        }
        return nil
    }

    private func processArguments(pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var buffer = [UInt8](repeating: 0, count: Int(ARG_MAX))
        var length = buffer.count
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0,
              length > MemoryLayout<Int32>.size else { return [] }

        // After argc and the executable path, NUL padding precedes argv[0].
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc >= 2 else { return [] }
        let payload = buffer[MemoryLayout<Int32>.size..<length]
        let argv = payload.drop(while: { $0 != 0 }).drop(while: { $0 == 0 })
        return argv.split(separator: 0, omittingEmptySubsequences: false).prefix(Int(argc))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    private func cwd(of process: ProcessInfo) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        if proc_pidinfo(process.pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size {
            let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { decodeCString($0) }
            return path.isEmpty ? nil : path
        }
        let now = Date()
        if let cached = fallbackDirectories[process.identity], cached.nextAttempt > now { return cached.path }
        let path = lsofDirectory(pid: process.pid)
        fallbackDirectories[process.identity] = (path, now.addingTimeInterval(30))
        return path
    }

    private func lsofDirectory(pid: pid_t) -> String? {
        let command = Process()
        let output = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        command.arguments = ["-a", "-p", String(pid), "-d", "cwd", "-Fn"]
        command.standardOutput = output
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .first { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
    }

    private func ttyName(_ device: UInt32) -> String {
        let ttyDevice: dev_t = Int32(bitPattern: device)
        if let name = devname(ttyDevice, mode_t(S_IFCHR)) {
            return String(cString: name)
        }
        return "\(device >> 24):\(device & 0x00ff_ffff)"
    }

    private func decodeCString(_ bytes: some Sequence<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private func decodeCString(_ bytes: [CChar]) -> String {
        decodeCString(bytes.lazy.map { UInt8(bitPattern: $0) })
    }
}
#else
package final class ProcessService {
    package init() {}
    package func snapshot() -> ProcessSnapshot? { ProcessSnapshot(sessions: [], liveAgentIDs: []) }
}
#endif
