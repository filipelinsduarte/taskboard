import Darwin
import Foundation
import OSLog
import Shared

enum HookDelivery {
    private static let log = Logger(subsystem: "dev.taskboard.taskos", category: "HookDelivery")
    static let storePath = ProcessInfo.processInfo.environment["TASKOS_STORE_PATH"]
    static let root = SessionSpool.root(storePath: storePath)

    static func store() throws -> TaskStore {
        if let storePath, !storePath.isEmpty { return try TaskStore(url: URL(fileURLWithPath: storePath)) }
        return try TaskStore.openLive()
    }

    static func drain() {
        do { try SessionSpool.drain(root: root, store: store()) }
        catch { log.error("Session event retry deferred") }
    }

    static func readPayload() throws -> Data {
        let deadline = DispatchTime.now().uptimeNanoseconds + 200_000_000
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        while data.count <= SessionCapture.maxPayload {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            let milliseconds = Int32((deadline - now + 999_999) / 1_000_000)
            guard poll(&input, 1, milliseconds) > 0 else { break }
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count == 0 { return data }
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        log.error("Hook stdin exceeded its read budget")
        throw TaskStoreError.invalid
    }

    static func deliver(tool: SessionTool, payload: Data) {
        do {
            guard let event = try SessionCapture.decodeHook(payload, tool: tool) else { return }
            try SessionSpool.enqueue(event, root: root)
            let worker = Process()
            worker.executableURL = Bundle.main.executableURL
            worker.arguments = ["--drain-session-spool"]
            worker.standardInput = FileHandle.nullDevice
            worker.standardOutput = FileHandle.nullDevice
            worker.standardError = FileHandle.nullDevice
            try worker.run()
        } catch { log.error("Session event delivery failed") }
    }

    static func forwardNotify(_ payload: String) {
        do {
            guard let original = try SessionSpool.originalNotify(root: root),
                  let executable = original.first else { return }
            let handler = Process()
            if executable.hasPrefix("/") {
                handler.executableURL = URL(fileURLWithPath: executable)
                handler.arguments = Array(original.dropFirst()) + [payload]
            } else {
                handler.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                handler.arguments = original + [payload]
            }
            handler.standardInput = FileHandle.nullDevice
            handler.standardOutput = FileHandle.nullDevice
            handler.standardError = FileHandle.nullDevice
            try handler.run()
        } catch { log.error("Original Codex notify delivery failed") }
    }
}
