import Foundation
import Shared

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--drain-session-spool"] {
    HookDelivery.drain()
    exit(EXIT_SUCCESS)
}
if arguments.count == 5, arguments.prefix(4) == ["session-event", "--tool", "codex", "--notify-argv"],
   let payload = arguments.last {
    HookDelivery.forwardNotify(payload)
    HookDelivery.deliver(tool: .codex, payload: Data(payload.utf8))
    exit(EXIT_SUCCESS)
}
if arguments == ["--help"] || arguments.isEmpty {
    print("""
    Usage: taskos add TITLE [--origin ORIGIN] [--kind KIND] [--due DATE] [--source-url URL]
           taskos update TASK_ID [--status STATUS] [--title TITLE] [--revision REVISION]
           taskos done TASK_ID
           taskos sync [--dry-run]
           taskos list [--status STATUS]
           taskos panel show|hide
           taskos session-event --tool claude|codex --stdin [--task-id TASK_ID]
    Use --json for JSON output and --idempotency-key KEY for add, update, or done.
    """)
    exit(EXIT_SUCCESS)
}

#if os(macOS)
if arguments.first == "panel" {
    guard arguments.count == 2, let command = PanelNotification(rawValue: arguments[1]) else {
        FileHandle.standardError.write(Data("Usage: taskos panel show|hide\n".utf8))
        exit(EXIT_FAILURE)
    }
    command.post()
    exit(EXIT_SUCCESS)
}
#endif

do {
    if arguments == ["sync"] || arguments == ["sync", "--dry-run"] {
        try await NotionSyncCommand.run(dryRun: arguments.contains("--dry-run"))
        exit(EXIT_SUCCESS)
    }
    if arguments.count == 5, arguments.first == "session-event", arguments.contains("--hook"),
       let tool = SessionTool(rawValue: arguments[2]) {
        HookDelivery.deliver(tool: tool, payload: try HookDelivery.readPayload())
        exit(EXIT_SUCCESS)
    }
    var input = Data()
    if arguments.first == "session-event", arguments.contains("--stdin") {
        while input.count <= SessionCapture.maxPayload {
            guard let chunk = try FileHandle.standardInput.read(upToCount: SessionCapture.maxPayload + 1 - input.count),
                  !chunk.isEmpty else { break }
            input.append(chunk)
        }
    }
    let command: TaskCommand
    if let path = ProcessInfo.processInfo.environment["TASKOS_STORE_PATH"], !path.isEmpty {
        command = try TaskCommand(store: TaskStore(url: URL(fileURLWithPath: path)), captureProcess: true)
    } else {
        command = TaskCommand(captureProcess: true)
    }
    let output = try command.run(arguments, input: input)
    if !output.isEmpty {
        FileHandle.standardOutput.write(output)
        FileHandle.standardOutput.write(Data([10]))
    }
} catch {
    if arguments.first == "session-event", arguments.contains("--hook") { exit(EXIT_SUCCESS) }
    let message: String
    if error is KeychainService.Failure {
        message = "Reconnect Notion: Keychain access is unavailable."
    } else {
        message = (error as? NotionSyncError)?.localizedDescription
            ?? (error as? TaskStoreError)?.localizedDescription
            ?? "Task OS could not process the request."
    }
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}
