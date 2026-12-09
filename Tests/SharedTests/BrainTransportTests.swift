#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import Shared

@Test func brainTransportUsesPrivateControlPathAndHardenedFlags() {
    let ctl = BrainTransport.privateControlPath(for: "remote-brain")
    #expect(!ctl.hasPrefix("/tmp/"))
    #expect(!ctl.contains("%C"))
    #expect(ctl.contains("TaskBoard/ssh/c-") || ctl.contains(".ssh/tb/c-"))
    #expect(BrainTransport.isControlPathSafeForUnixSocket(ctl))

    var sun = sockaddr_un()
    let sunPathCap = MemoryLayout.size(ofValue: sun.sun_path)
    let simulatedTempPath = ctl + ".0123456789abcdef"
    #expect(simulatedTempPath.utf8.count < sunPathCap)

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(fd >= 0)
    if fd >= 0 {
        defer {
            Darwin.close(fd)
            unlink(simulatedTempPath)
        }
        unlink(simulatedTempPath)
        sun.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &sun.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: sunPathCap) { cstr in
                _ = simulatedTempPath.withCString { src in
                    strlcpy(cstr, src, sunPathCap)
                }
            }
        }
        let bindRC = withUnsafePointer(to: &sun) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bindRC == 0)
    }

    let muxArgs = BrainTransport.sshArguments(
        target: "remote-brain",
        explicitIdentity: false,
        useControlMaster: true,
        connectTimeout: 5,
        remoteCommand: "echo ok"
    )
    #expect(muxArgs.contains("BatchMode=yes"))
    #expect(muxArgs.contains("IdentitiesOnly=yes"))
    #expect(muxArgs.contains("ServerAliveCountMax=2"))
    #expect(muxArgs.contains("TCPKeepAlive=yes"))
    #expect(muxArgs.contains("ControlMaster=auto"))
    #expect(muxArgs.contains("ControlPersist=90"))
    #expect(muxArgs.contains("ControlPath=\(ctl)"))

    let directArgs = BrainTransport.sshArguments(
        target: "alex@192.0.2.10",
        explicitIdentity: true,
        useControlMaster: false,
        connectTimeout: 5,
        remoteCommand: "echo ok"
    )
    #expect(directArgs.contains("ControlMaster=no"))
    #expect(directArgs.contains("ControlPath=none"))
    #expect(directArgs.last == "echo ok")
}

@Test func brainTransportFailureAndMergeSemantics() {
    let sshDown = BrainExecResult(
        stdout: Data(), stderr: Data("Connection timed out".utf8),
        exitCode: 255, timedOut: false, launchError: nil,
        routeUsed: "remote-host", latencyMs: 5000, retriedDirect: false
    )
    #expect(sshDown.isTransportFailure)
    #expect(BrainTransport.isRsyncTransportFailure(sshDown))
    #expect(!sshDown.ok)

    let rsyncEOF = BrainExecResult(
        stdout: Data(), stderr: Data("rsync: error: unexpected end of file".utf8),
        exitCode: 12, timedOut: false, launchError: nil,
        routeUsed: "rsync-remote", latencyMs: 1300, retriedDirect: false
    )
    #expect(BrainTransport.isRsyncTransportFailure(rsyncEOF))

    let rsyncMissingFile = BrainExecResult(
        stdout: Data(), stderr: Data("rsync: link_stat failed: No such file or directory".utf8),
        exitCode: 23, timedOut: false, launchError: nil,
        routeUsed: "rsync-remote", latencyMs: 320, retriedDirect: false
    )
    #expect(!BrainTransport.isRsyncTransportFailure(rsyncMissingFile))

    let healthy = BrainExecResult(
        stdout: Data("TASKBOARD_REMOTE_OK\n".utf8), stderr: Data(),
        exitCode: 0, timedOut: false, launchError: nil,
        routeUsed: "local", latencyMs: 2, retriedDirect: false
    )
    #expect(!healthy.isTransportFailure)
    #expect(!BrainTransport.isRsyncTransportFailure(healthy))
    #expect(healthy.ok)

    let merged = BrainTransport.mergeFailoverRoutes(
        primary: [("remote-host", "brainhost", false)],
        discovered: [("tailscale-live-ip", "alex@192.0.2.10", true)],
        fallbacks: [("tailscale-ip", "alex@192.0.2.10", true), ("tailscale-dns", "alex@brain-host.tailnet.ts.net", true)]
    )
    #expect(merged.map(\.target) == ["brainhost", "alex@192.0.2.10", "alex@brain-host.tailnet.ts.net"])
}
#endif
