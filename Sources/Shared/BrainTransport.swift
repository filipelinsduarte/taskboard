#if os(macOS)
import Darwin
import Foundation

// MARK: - Local-First Brain Configuration (~/.taskboard/config.json) + Optional Remote SSH Transport

package struct BrainConfig: Sendable {
    package let brainHome: URL
    package let userName: String
    package let emailSignoff: String
    package let remoteEnabled: Bool
    package let remoteHost: String
    package let remoteUser: String
    package let remoteTailscaleIP: String
    package let remoteTailscaleDNS: String
    package let remoteBrainHome: String

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: BrainConfig?
        private var loadedAt: Date?

        func get(loader: () -> BrainConfig) -> BrainConfig {
            lock.lock()
            defer { lock.unlock() }
            if let cached, let loadedAt, Date().timeIntervalSince(loadedAt) < 5.0 {
                return cached
            }
            let fresh = loader()
            cached = fresh
            loadedAt = Date()
            return fresh
        }

        func invalidate() {
            lock.lock()
            defer { lock.unlock() }
            cached = nil
            loadedAt = nil
        }
    }

    private static let cache = CacheBox()

    package static func invalidateCache() {
        cache.invalidate()
    }

    package static var current: BrainConfig {
        cache.get { loadFresh() }
    }

    package static var defaultBrainHome: URL {
        if let env = ProcessInfo.processInfo.environment["TASKBOARD_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            let expanded = (env as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".taskboard", isDirectory: true)
    }

    private static func loadFresh() -> BrainConfig {
        let home = defaultBrainHome
        let fallbackName: String = {
            let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
            if !full.isEmpty { return full }
            let user = NSUserName().trimmingCharacters(in: .whitespacesAndNewlines)
            return user.isEmpty ? "User" : user
        }()
        let cfgURL = home.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: cfgURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return BrainConfig(
                brainHome: home,
                userName: fallbackName,
                emailSignoff: "Thanks,\n\(fallbackName)",
                remoteEnabled: false,
                remoteHost: "",
                remoteUser: "",
                remoteTailscaleIP: "",
                remoteTailscaleDNS: "",
                remoteBrainHome: "~/.taskboard"
            )
        }

        let userName = (root["user_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (userName?.isEmpty == false) ? userName! : fallbackName
        let signoff = (root["email_signoff"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSignoff = (signoff?.isEmpty == false) ? signoff! : "Thanks,\n\(resolvedName)"

        let remote = root["remote"] as? [String: Any] ?? [:]
        let rHost = (remote["host"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rUser = (remote["user"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rIP = (remote["tailscale_ip"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rDNS = (remote["tailscale_dns"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rHomeRaw = (remote["brain_home"] as? String ?? "~/.taskboard").trimmingCharacters(in: .whitespacesAndNewlines)
        let rHome = rHomeRaw.isEmpty ? "~/.taskboard" : rHomeRaw
        let rEnabled = (remote["enabled"] as? Bool ?? false) && (!rHost.isEmpty || !rIP.isEmpty || !rDNS.isEmpty)

        return BrainConfig(
            brainHome: home,
            userName: resolvedName,
            emailSignoff: resolvedSignoff,
            remoteEnabled: rEnabled,
            remoteHost: rHost,
            remoteUser: rUser,
            remoteTailscaleIP: rIP,
            remoteTailscaleDNS: rDNS,
            remoteBrainHome: rHome
        )
    }

    package static func resolveLocalBin(_ name: String) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var candidates: [String] = [
            current.brainHome.appendingPathComponent("bin/\(name)").path,
            home.appendingPathComponent(".local/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("brain/bin/\(name)").path)
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }
}

package struct BrainExecResult: Sendable {
    package let stdout: Data
    package let stderr: Data
    package let exitCode: Int32
    package let timedOut: Bool
    package let launchError: String?
    package let routeUsed: String
    package let latencyMs: Int
    package let retriedDirect: Bool

    package init(
        stdout: Data,
        stderr: Data,
        exitCode: Int32,
        timedOut: Bool,
        launchError: String?,
        routeUsed: String,
        latencyMs: Int,
        retriedDirect: Bool
    ) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.launchError = launchError
        self.routeUsed = routeUsed
        self.latencyMs = latencyMs
        self.retriedDirect = retriedDirect
    }

    package var ok: Bool {
        launchError == nil && !timedOut && exitCode == 0
    }

    package var isTransportFailure: Bool {
        launchError != nil || timedOut || exitCode == 255
    }

    package var stderrText: String {
        String(data: stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    package var stdoutText: String {
        String(data: stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

package struct BrainHealthReport: Sendable, Equatable {
    package let reachable: Bool
    package let routeUsed: String
    package let latencyMs: Int
    package let remoteHost: String
    package let detail: String
    package let checkedAt: Date
}

package enum BrainTransport {
    package typealias FailoverRoute = (label: String, target: String, explicitIdentity: Bool)

    package static var tailscaleIP: String { BrainConfig.current.remoteTailscaleIP }
    package static var tailscaleMagicDNS: String { BrainConfig.current.remoteTailscaleDNS }
    package static var remoteUser: String { BrainConfig.current.remoteUser }
    package static var primaryAlias: String { BrainConfig.current.remoteHost }

    package static let maxSafeControlPathBytes: Int = {
        var addr = sockaddr_un()
        let sunPathCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        return max(40, sunPathCapacity - 20)
    }()

    package static var failoverRoutes: [FailoverRoute] {
        let cfg = BrainConfig.current
        var out: [FailoverRoute] = []
        if !cfg.remoteHost.isEmpty {
            let target = cfg.remoteUser.isEmpty || cfg.remoteHost.contains("@")
                ? cfg.remoteHost
                : "\(cfg.remoteUser)@\(cfg.remoteHost)"
            out.append(("remote-host", target, false))
        }
        if !cfg.remoteTailscaleIP.isEmpty {
            let target = cfg.remoteUser.isEmpty
                ? cfg.remoteTailscaleIP
                : "\(cfg.remoteUser)@\(cfg.remoteTailscaleIP)"
            out.append(("tailscale-ip", target, true))
        }
        if !cfg.remoteTailscaleDNS.isEmpty {
            let target = cfg.remoteUser.isEmpty
                ? cfg.remoteTailscaleDNS
                : "\(cfg.remoteUser)@\(cfg.remoteTailscaleDNS)"
            out.append(("tailscale-dns", target, true))
        }
        return out
    }

    private final class RouteCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var discoveredRoutes: [FailoverRoute] = []
        private var discoveredAt: Date?
        private var preferredRoute: FailoverRoute?
        private var preferredAt: Date?

        func cachedDiscovery(ttlSeconds: TimeInterval) -> [FailoverRoute]? {
            lock.lock()
            defer { lock.unlock() }
            guard let ts = discoveredAt else { return nil }
            let effectiveTTL = discoveredRoutes.isEmpty ? min(ttlSeconds, 15.0) : ttlSeconds
            guard Date().timeIntervalSince(ts) < effectiveTTL else { return nil }
            return discoveredRoutes
        }

        func storeDiscovery(_ routes: [FailoverRoute]) {
            lock.lock()
            defer { lock.unlock() }
            discoveredRoutes = routes
            discoveredAt = Date()
        }

        func currentPreferredRoute(ttlSeconds: TimeInterval = 300.0) -> FailoverRoute? {
            lock.lock()
            defer { lock.unlock() }
            guard let route = preferredRoute, let ts = preferredAt else { return nil }
            if Date().timeIntervalSince(ts) >= ttlSeconds {
                preferredRoute = nil
                preferredAt = nil
                return nil
            }
            return route
        }

        func recordWorkingRoute(_ route: FailoverRoute) {
            lock.lock()
            defer { lock.unlock() }
            if route.target == BrainTransport.primaryAlias {
                preferredRoute = nil
                preferredAt = nil
            } else {
                preferredRoute = route
                preferredAt = Date()
            }
        }

        func clearPreferredRoute() {
            lock.lock()
            defer { lock.unlock() }
            preferredRoute = nil
            preferredAt = nil
        }
    }

    private static let routeCache = RouteCacheBox()

    /// True by default (local-first MacBook mode). Returns false only when the user explicitly
    /// configures a remote Brain host in `~/.taskboard/config.json`.
    package static func isLocalPrimaryBrainHost() -> Bool {
        !BrainConfig.current.remoteEnabled
    }

    /// Executes a TaskBoard Brain binary (`taskboard-brain`, `taskboard-tools`, `taskboard-chief`,
    /// `taskboard-chat-stdin`) locally by default, or on the configured remote SSH host when enabled.
    package static func runBrainBin(
        _ name: String,
        args: [String],
        stdinData: Data? = nil,
        timeoutSeconds: Double = 25
    ) -> BrainExecResult {
        let cfg = BrainConfig.current
        if !cfg.remoteEnabled {
            guard let exe = BrainConfig.resolveLocalBin(name) else {
                return BrainExecResult(
                    stdout: Data(),
                    stderr: Data("Local binary '\(name)' not found. Run scripts/setup.sh to install TaskBoard Brain.".utf8),
                    exitCode: 127,
                    timedOut: false,
                    launchError: "Missing local binary: \(name)",
                    routeUsed: "local",
                    latencyMs: 0,
                    retriedDirect: false
                )
            }
            return runProcess(
                executablePath: exe,
                arguments: args,
                stdinData: stdinData,
                timeoutSeconds: timeoutSeconds,
                routeLabel: "local",
                retriedDirect: false
            )
        }

        let remoteBin = "\(cfg.remoteBrainHome)/bin/\(name)"
        let escapedArgs = args.map(shellSingleQuote).joined(separator: " ")
        let remoteCmd = escapedArgs.isEmpty ? remoteBin : "\(remoteBin) \(escapedArgs)"
        return runRemote(
            command: remoteCmd,
            stdinData: stdinData,
            timeoutSeconds: timeoutSeconds,
            connectTimeout: 6,
            allowControlMaster: true
        )
    }

    /// Best-effort mirrors a relative file inside the Brain directory to an optional remote host.
    /// No-op in local-first mode.
    package static func mirrorBrainFileIfRemote(relativePath: String, data: Data) {
        let cfg = BrainConfig.current
        guard cfg.remoteEnabled else { return }
        let safeRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !safeRel.isEmpty, !safeRel.contains("..") else { return }
        let remoteTarget = "\(cfg.remoteBrainHome)/\(safeRel)"
        let remoteDir = (remoteTarget as NSString).deletingLastPathComponent
        let cmd = "mkdir -p \(shellSingleQuote(remoteDir)) && tmp=\(shellSingleQuote(remoteTarget)).tmp.$$ && cat > \"$tmp\" && chmod 600 \"$tmp\" && mv \"$tmp\" \(shellSingleQuote(remoteTarget))"
        _ = runRemote(command: cmd, stdinData: data, timeoutSeconds: 12, connectTimeout: 4, allowControlMaster: true)
    }

    package static func controlDirectoryURL() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/TaskBoard/ssh", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private static func shortControlFallbackDirectoryURL() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/tb", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private static func fnv1a32Hex(_ input: String) -> String {
        var hash: UInt32 = 2166136261
        for b in input.utf8 {
            hash ^= UInt32(b)
            hash = hash &* 16777619
        }
        return String(format: "%08x", hash)
    }

    package static func isControlPathSafeForUnixSocket(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("%C") && path.utf8.count <= maxSafeControlPathBytes
    }

    package static func privateControlPath(for target: String = primaryAlias) -> String {
        let tag = "c-\(fnv1a32Hex(target.lowercased()))"
        let primaryCandidate = controlDirectoryURL().appendingPathComponent(tag).path
        if isControlPathSafeForUnixSocket(primaryCandidate) {
            return primaryCandidate
        }
        let shortCandidate = shortControlFallbackDirectoryURL().appendingPathComponent(tag).path
        if isControlPathSafeForUnixSocket(shortCandidate) {
            return shortCandidate
        }
        return primaryCandidate
    }

    package static func identityFilePath() -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/id_ed25519").path
    }

    package static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    package static func evictStaleControlSockets() {
        let fm = FileManager.default
        let privateDirs = [
            controlDirectoryURL(),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/tb", isDirectory: true),
        ]
        for ctlDir in privateDirs {
            if let entries = try? fm.contentsOfDirectory(at: ctlDir, includingPropertiesForKeys: nil) {
                for url in entries where url.lastPathComponent.hasPrefix("ctl-") || url.lastPathComponent.hasPrefix("c-") {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    package static func parseTailscaleStatusJSON(_ data: Data) -> [FailoverRoute] {
        let cfg = BrainConfig.current
        guard cfg.remoteEnabled,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peers = root["Peer"] as? [String: Any] else {
            return []
        }

        let matchHost = cfg.remoteHost.lowercased()
        let matchDNS = cfg.remoteTailscaleDNS.lowercased()
        let ipv4Allowed = CharacterSet(charactersIn: "0123456789.")
        let dnsAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")

        var routes: [FailoverRoute] = []
        var seen = Set<String>()
        for rawPeer in peers.values {
            guard let peer = rawPeer as? [String: Any] else { continue }
            let rawHost = (peer["HostName"] as? String ?? "").lowercased()
            let rawDNS = (peer["DNSName"] as? String ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\r\n"))
                .lowercased()
            let matchesConfigured = (!matchHost.isEmpty && (rawHost == matchHost || rawDNS.hasPrefix(matchHost + ".")))
                || (!matchDNS.isEmpty && rawDNS == matchDNS)
            guard matchesConfigured else { continue }

            let ips = (peer["TailscaleIPs"] as? [String] ?? []).filter { ip in
                !ip.isEmpty && ip.contains(".") && !ip.contains(":") && ip.unicodeScalars.allSatisfy { ipv4Allowed.contains($0) }
            }
            for ip in ips {
                let target = cfg.remoteUser.isEmpty ? ip : "\(cfg.remoteUser)@\(ip)"
                if seen.insert(target.lowercased()).inserted {
                    routes.append(("tailscale-live-ip", target, true))
                }
            }
            if !rawDNS.isEmpty && rawDNS.contains(".") && rawDNS.unicodeScalars.allSatisfy({ dnsAllowed.contains($0) }) {
                let target = cfg.remoteUser.isEmpty ? rawDNS : "\(cfg.remoteUser)@\(rawDNS)"
                if seen.insert(target.lowercased()).inserted {
                    routes.append(("tailscale-live-dns", target, true))
                }
            }
        }
        return routes
    }

    package static func discoverLiveTailscaleRoutes(forceRefresh: Bool = false) -> [FailoverRoute] {
        guard BrainConfig.current.remoteEnabled else { return [] }
        if !forceRefresh, let cached = routeCache.cachedDiscovery(ttlSeconds: 60.0) {
            return cached
        }
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
        ]
        guard let tsBin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            routeCache.storeDiscovery([])
            return []
        }
        let res = runProcess(
            executablePath: tsBin,
            arguments: ["status", "--json"],
            stdinData: nil,
            timeoutSeconds: 2.5,
            routeLabel: "tailscale-discovery",
            retriedDirect: false
        )
        let routes = res.ok ? parseTailscaleStatusJSON(res.stdout) : []
        routeCache.storeDiscovery(routes)
        return routes
    }

    package static func mergeFailoverRoutes(
        primary: [FailoverRoute],
        discovered: [FailoverRoute],
        fallbacks: [FailoverRoute]
    ) -> [FailoverRoute] {
        var merged: [FailoverRoute] = []
        var seen = Set<String>()
        for list in [primary, discovered, fallbacks] {
            for route in list {
                let key = route.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                merged.append(route)
            }
        }
        return merged
    }

    package static func resolvedFailoverRoutes(refreshDiscovery: Bool = false) -> [FailoverRoute] {
        let configured = failoverRoutes
        guard !configured.isEmpty else { return [] }
        let primary = Array(configured.prefix(1))
        let staticFallbacks = Array(configured.dropFirst())
        let discovered = discoverLiveTailscaleRoutes(forceRefresh: refreshDiscovery)
        return mergeFailoverRoutes(primary: primary, discovered: discovered, fallbacks: staticFallbacks)
    }

    package static func isRsyncTransportFailure(_ result: BrainExecResult) -> Bool {
        if result.ok { return false }
        if result.launchError != nil || result.timedOut { return true }
        if [12, 20, 30, 35, 255].contains(result.exitCode) { return true }
        let err = result.stderrText.lowercased()
        let hints = [
            "unexpected end of file", "connection closed", "connection reset",
            "connection refused", "operation timed out", "connection timed out",
            "broken pipe", "no route to host", "could not resolve",
            "too long for unix domain socket", "control socket", "mux_client", "ssh: connect to host",
        ]
        return hints.contains(where: { err.contains($0) })
    }

    package static func sshArguments(
        target: String,
        explicitIdentity: Bool,
        useControlMaster: Bool,
        connectTimeout: Int = 5,
        remoteCommand: String
    ) -> [String] {
        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "IdentitiesOnly=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=\(max(2, min(connectTimeout, 15)))",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "-o", "TCPKeepAlive=yes",
        ]
        if explicitIdentity {
            let keyPath = identityFilePath()
            if FileManager.default.fileExists(atPath: keyPath) {
                args.append(contentsOf: ["-i", keyPath])
            }
        }
        let ctlPath = useControlMaster ? privateControlPath(for: target) : ""
        if useControlMaster && isControlPathSafeForUnixSocket(ctlPath) {
            args.append(contentsOf: [
                "-o", "ControlMaster=auto",
                "-o", "ControlPersist=90",
                "-o", "ControlPath=\(ctlPath)",
            ])
        } else {
            args.append(contentsOf: [
                "-o", "ControlMaster=no",
                "-o", "ControlPath=none",
            ])
        }
        args.append(target)
        args.append(remoteCommand)
        return args
    }

    package static func rsyncSSHTransportCommand(
        target: String,
        explicitIdentity: Bool,
        useControlMaster: Bool,
        connectTimeout: Int = 6
    ) -> String {
        var parts: [String] = [
            "ssh",
            "-o", "BatchMode=yes",
            "-o", "IdentitiesOnly=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=\(max(2, min(connectTimeout, 15)))",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "-o", "TCPKeepAlive=yes",
        ]
        if explicitIdentity {
            let keyPath = identityFilePath()
            if FileManager.default.fileExists(atPath: keyPath) {
                parts.append(contentsOf: ["-i", shellSingleQuote(keyPath)])
            }
        }
        let ctlPath = useControlMaster ? privateControlPath(for: target) : ""
        if useControlMaster && isControlPathSafeForUnixSocket(ctlPath) {
            parts.append(contentsOf: [
                "-o", "ControlMaster=auto",
                "-o", "ControlPersist=90",
                "-o", "ControlPath=\(shellSingleQuote(ctlPath))",
            ])
        } else {
            parts.append(contentsOf: [
                "-o", "ControlMaster=no",
                "-o", "ControlPath=none",
            ])
        }
        return parts.joined(separator: " ")
    }

    package static func runRemote(
        command: String,
        stdinData: Data? = nil,
        timeoutSeconds: Double = 15,
        connectTimeout: Int = 5,
        allowControlMaster: Bool = true
    ) -> BrainExecResult {
        let configured = failoverRoutes
        guard BrainConfig.current.remoteEnabled, !configured.isEmpty else {
            return BrainExecResult(
                stdout: Data(),
                stderr: Data("Remote Brain host is not enabled in ~/.taskboard/config.json".utf8),
                exitCode: 255,
                timedOut: false,
                launchError: "Remote Brain not configured (running local-first)",
                routeUsed: "local",
                latencyMs: 0,
                retriedDirect: false
            )
        }

        if allowControlMaster {
            let fastRoute = routeCache.currentPreferredRoute() ?? configured[0]
            let firstArgs = sshArguments(
                target: fastRoute.target,
                explicitIdentity: fastRoute.explicitIdentity,
                useControlMaster: true,
                connectTimeout: connectTimeout,
                remoteCommand: command
            )
            let first = runProcess(
                executablePath: "/usr/bin/ssh",
                arguments: firstArgs,
                stdinData: stdinData,
                timeoutSeconds: timeoutSeconds,
                routeLabel: fastRoute.label,
                retriedDirect: false
            )
            if !first.isTransportFailure {
                return first
            }
            evictStaleControlSockets()
            routeCache.clearPreferredRoute()
        }

        var lastResult = BrainExecResult(
            stdout: Data(),
            stderr: Data(),
            exitCode: 255,
            timedOut: false,
            launchError: "No remote host routes available",
            routeUsed: "none",
            latencyMs: 0,
            retriedDirect: true
        )
        let directTimeout = max(6.0, min(timeoutSeconds, 25.0))
        let directConnectTimeout = max(connectTimeout, 7)
        for route in resolvedFailoverRoutes(refreshDiscovery: true) {
            let directArgs = sshArguments(
                target: route.target,
                explicitIdentity: route.explicitIdentity,
                useControlMaster: false,
                connectTimeout: directConnectTimeout,
                remoteCommand: command
            )
            let attempt = runProcess(
                executablePath: "/usr/bin/ssh",
                arguments: directArgs,
                stdinData: stdinData,
                timeoutSeconds: directTimeout,
                routeLabel: "\(route.label)-direct",
                retriedDirect: true
            )
            lastResult = attempt
            if !attempt.isTransportFailure {
                routeCache.recordWorkingRoute(route)
                return attempt
            }
        }
        return lastResult
    }

    package static func probeHealth(flushSocketsFirst: Bool = false) -> BrainHealthReport {
        if isLocalPrimaryBrainHost() {
            let hasBin = BrainConfig.resolveLocalBin("taskboard-brain") != nil
            return BrainHealthReport(
                reachable: hasBin,
                routeUsed: "local",
                latencyMs: 1,
                remoteHost: ProcessInfo.processInfo.hostName,
                detail: hasBin ? "Local Brain ready (~/.taskboard)" : "Run scripts/setup.sh to install local Brain",
                checkedAt: Date()
            )
        }
        if flushSocketsFirst {
            evictStaleControlSockets()
            routeCache.clearPreferredRoute()
        }
        let res = runRemote(
            command: "echo TASKBOARD_REMOTE_OK && hostname",
            stdinData: nil,
            timeoutSeconds: 8,
            connectTimeout: 4,
            allowControlMaster: !flushSocketsFirst
        )
        if res.ok && res.stdoutText.contains("TASKBOARD_REMOTE_OK") {
            let lines = res.stdoutText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            let host = lines.dropFirst().first(where: { !$0.isEmpty }) ?? BrainConfig.current.remoteHost
            return BrainHealthReport(
                reachable: true,
                routeUsed: res.routeUsed,
                latencyMs: res.latencyMs,
                remoteHost: host,
                detail: "Connected via \(res.routeUsed) (\(res.latencyMs) ms)",
                checkedAt: Date()
            )
        }
        let reason = res.launchError ?? (res.timedOut ? "SSH probe timed out" : (res.stderrText.isEmpty ? "SSH exit \(res.exitCode)" : String(res.stderrText.prefix(140))))
        return BrainHealthReport(
            reachable: false,
            routeUsed: res.routeUsed,
            latencyMs: res.latencyMs,
            remoteHost: "",
            detail: reason,
            checkedAt: Date()
        )
    }

    package static func rsyncFromRemote(
        remotePath: String,
        localDestinationDir: String,
        timeoutSeconds: Double = 20
    ) -> BrainExecResult {
        let configured = failoverRoutes
        guard BrainConfig.current.remoteEnabled, !configured.isEmpty else {
            return BrainExecResult(
                stdout: Data(),
                stderr: Data(),
                exitCode: 0,
                timedOut: false,
                launchError: nil,
                routeUsed: "local",
                latencyMs: 0,
                retriedDirect: false
            )
        }
        let quotedRemote = shellSingleQuote(remotePath)
        let fastRoute = routeCache.currentPreferredRoute() ?? configured[0]
        let firstTransport = rsyncSSHTransportCommand(
            target: fastRoute.target,
            explicitIdentity: fastRoute.explicitIdentity,
            useControlMaster: true,
            connectTimeout: 6
        )
        let first = runProcess(
            executablePath: "/usr/bin/rsync",
            arguments: ["-rtz", "--no-links", "-e", firstTransport, "\(fastRoute.target):\(quotedRemote)", localDestinationDir],
            stdinData: nil,
            timeoutSeconds: timeoutSeconds,
            routeLabel: "rsync-\(fastRoute.label)",
            retriedDirect: false
        )
        if first.ok || !isRsyncTransportFailure(first) {
            return first
        }
        evictStaleControlSockets()
        routeCache.clearPreferredRoute()
        var lastResult = first
        let directTimeout = max(20.0, timeoutSeconds)
        for route in resolvedFailoverRoutes(refreshDiscovery: true) {
            let directTransport = rsyncSSHTransportCommand(
                target: route.target,
                explicitIdentity: route.explicitIdentity,
                useControlMaster: false,
                connectTimeout: 8
            )
            let attempt = runProcess(
                executablePath: "/usr/bin/rsync",
                arguments: ["-rtz", "--no-links", "-e", directTransport, "\(route.target):\(quotedRemote)", localDestinationDir],
                stdinData: nil,
                timeoutSeconds: directTimeout,
                routeLabel: "rsync-\(route.label)-direct",
                retriedDirect: true
            )
            lastResult = attempt
            if attempt.ok {
                routeCache.recordWorkingRoute(route)
                return attempt
            }
            if !isRsyncTransportFailure(attempt) {
                return attempt
            }
        }
        return lastResult
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        stdinData: Data?,
        timeoutSeconds: Double,
        routeLabel: String,
        retriedDirect: Bool
    ) -> BrainExecResult {
        let started = Date()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let inPipe: Pipe?
        if stdinData != nil {
            let p = Pipe()
            proc.standardInput = p
            inPipe = p
        } else {
            proc.standardInput = FileHandle.nullDevice
            inPipe = nil
        }

        do {
            try proc.run()
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            return BrainExecResult(
                stdout: Data(),
                stderr: Data(),
                exitCode: -1,
                timedOut: false,
                launchError: error.localizedDescription,
                routeUsed: routeLabel,
                latencyMs: ms,
                retriedDirect: retriedDirect
            )
        }

        if let stdinData, let inPipe {
            DispatchQueue.global(qos: .userInitiated).async {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? inPipe.fileHandleForWriting.close()
            }
        }

        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }

        let timedOut: Bool
        if sem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            timedOut = true
            let pid = proc.processIdentifier
            proc.terminate()
            if sem.wait(timeout: .now() + 0.6) == .timedOut, pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
                _ = sem.wait(timeout: .now() + 0.4)
            }
        } else {
            timedOut = false
        }

        _ = readGroup.wait(timeout: .now() + 2.0)
        let ms = max(1, Int(Date().timeIntervalSince(started) * 1000))
        return BrainExecResult(
            stdout: outBox.data,
            stderr: errBox.data,
            exitCode: timedOut ? 124 : proc.terminationStatus,
            timedOut: timedOut,
            launchError: nil,
            routeUsed: routeLabel,
            latencyMs: ms,
            retriedDirect: retriedDirect
        )
    }

    package static func isLocalPortListening(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = Darwin.poll(&pfd, 1, 250)
        guard ready > 0 else { return false }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0 else { return false }
        return soErr == 0
    }

    package static func ensureLocalPortForward(
        localPort: Int,
        remotePort: Int? = nil,
        timeoutSeconds: Double = 8.0
    ) -> (ok: Bool, routeUsed: String, detail: String) {
        let targetRemotePort = remotePort ?? localPort
        guard (1024...65535).contains(localPort), (1024...65535).contains(targetRemotePort) else {
            return (false, "invalid", "Invalid localhost port")
        }
        if isLocalPortListening(localPort) {
            return (true, "local", "Already listening on localhost:\(localPort)")
        }
        if isLocalPrimaryBrainHost() {
            return (false, "local", "Port \(localPort) is not listening locally")
        }

        let keyPath = identityFilePath()
        let hasKey = FileManager.default.fileExists(atPath: keyPath)
        var lastError = "Could not open SSH tunnel to remote Brain host"

        let preferred: [FailoverRoute] = routeCache.currentPreferredRoute().map { [$0] } ?? []
        let routes = mergeFailoverRoutes(
            primary: preferred,
            discovered: resolvedFailoverRoutes(refreshDiscovery: true),
            fallbacks: []
        )
        for route in routes {
            var args: [String] = [
                "-f", "-N",
                "-o", "BatchMode=yes",
                "-o", "ExitOnForwardFailure=yes",
                "-o", "IdentitiesOnly=yes",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "ConnectTimeout=6",
                "-o", "ServerAliveInterval=15",
                "-o", "ServerAliveCountMax=3",
                "-o", "TCPKeepAlive=yes",
                "-o", "ControlMaster=no",
                "-o", "ControlPath=none",
                "-L", "127.0.0.1:\(localPort):127.0.0.1:\(targetRemotePort)",
            ]
            if route.explicitIdentity && hasKey {
                args.append(contentsOf: ["-i", keyPath])
            }
            args.append(route.target)

            let exec = runProcess(
                executablePath: "/usr/bin/ssh",
                arguments: args,
                stdinData: nil,
                timeoutSeconds: min(timeoutSeconds, 8.0),
                routeLabel: route.label,
                retriedDirect: false
            )
            if exec.ok || isLocalPortListening(localPort) {
                let deadline = Date().addingTimeInterval(3.0)
                while Date() < deadline {
                    if isLocalPortListening(localPort) {
                        routeCache.recordWorkingRoute(route)
                        return (true, route.label, "Forwarded localhost:\(localPort) via \(route.label)")
                    }
                    Thread.sleep(forTimeInterval: 0.12)
                }
            }
            let errText = exec.stderrText
            if !errText.isEmpty {
                lastError = String(errText.prefix(160))
            }
        }
        return (false, "failed", lastError)
    }
}
#endif
