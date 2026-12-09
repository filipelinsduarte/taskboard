#if os(macOS)
import AppKit
import Foundation
import Shared

/// Periodically exports Your recent sent AND inbound Gmail metadata (read-only via TaskBoard's
/// connected `GmailSender` token, zero Keychain prompts, using `/messages` so replies on older
/// threads are never dropped) and runs `taskos-reconcile.py` so tasks automatically self-update
/// across their full lifecycle (`Archived`, `Done`, `Waiting on others`, reopened `To do`, and
/// live context notes) and stream fresh evidence to the Brain host brain.
@MainActor
final class V2ActivityReconciler {
    static let shared = V2ActivityReconciler()

    private var timerTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var isRunning = false

    private struct GmailSnapshot: Codable {
        let exportedAt: String
        let account: String
        let messages: [GmailRecentMessage]
    }

    static var sentSnapshotURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/recent-gmail-sent.json")
    }

    static var inboxSnapshotURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/recent-gmail-inbox.json")
    }

    static var reconcileScriptPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TaskOS/taskos-reconcile.py")
            .path
    }

    func startScheduledReconciliation() {
        guard timerTask == nil else { return }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    _ = await self?.exportSentAndReconcile(triggerBoardRefresh: true)
                }
            }
        }
        timerTask = Task { @MainActor [weak self] in
            // Wait 10s after launch so initial board paint & sync stay instantaneous
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            while !Task.isCancelled {
                _ = await self?.exportSentAndReconcile(triggerBoardRefresh: true)
                try? await Task.sleep(nanoseconds: 300_000_000_000) // every 5 minutes
            }
        }
    }

    @discardableResult
    func exportSentAndReconcile(triggerBoardRefresh: Bool = false) async -> (exportedCount: Int, inboxCount: Int, reconcileOutput: String) {
        guard !isRunning else { return (0, 0, "already running") }
        isRunning = true
        defer { isRunning = false }

        let (sentCount, inboxCount) = await exportRecentGmailActivity()
        let out = await runReconcilerScript()
        V2ReconcileHighlightsStore.shared.reload()

        if triggerBoardRefresh, (out.contains("EVOLVED:") || out.contains("UPDATED:") || out.contains("ANNOTATED:")) {
            NotificationCenter.default.post(name: .v2RequestManualNotionSync, object: nil)
        }
        return (sentCount, inboxCount, out)
    }

    private func exportRecentGmailActivity() async -> (sentCount: Int, inboxCount: Int) {
        let gmailAccount = GmailSender.shared.account
        let outlookAccount = OutlookSender.shared.account
        guard (gmailAccount?.isEmpty == false) || (outlookAccount?.isEmpty == false) else {
            return (0, 0)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var selfHints: [String] = []
        if let gmail = gmailAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !gmail.isEmpty {
            selfHints.append(gmail)
        }
        if let outlook = outlookAccount?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !outlook.isEmpty {
            selfHints.append(outlook)
        }
        let configuredUser = BrainConfig.current.userName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !configuredUser.isEmpty && configuredUser != "you" {
            selfHints.append(configuredUser)
        }
        var allSent: [GmailRecentMessage] = []
        var allInbox: [GmailRecentMessage] = []

        // 1. Export Gmail recent sent + inbox if connected
        if let account = gmailAccount, !account.isEmpty {
            do {
                let sentQuery = "in:sent newer_than:14d -subject:\"Updated invitation:\" -subject:\"Invitation:\" -subject:\"Accepted:\" -subject:\"Declined:\" -subject:\"Canceled event:\" -subject:\"Agent updates:\""
                let rawSent = try await GmailSender.shared.recentMessages(
                    query: sentQuery,
                    limit: 120,
                    direction: "outbound"
                )
                allSent.append(contentsOf: rawSent.filter { msg in
                    if selfHints.isEmpty { return true }
                    let fromLower = msg.from.lowercased()
                    return selfHints.contains(where: { fromLower.contains($0) })
                })
            } catch {}

            do {
                let inboxQuery = "in:inbox newer_than:7d -category:promotions -category:social -category:updates -from:noreply -from:no-reply -subject:\"Agent updates:\""
                let rawInbox = try await GmailSender.shared.recentMessages(
                    query: inboxQuery,
                    limit: 60,
                    direction: "inbound"
                )
                allInbox.append(contentsOf: rawInbox.filter { msg in
                    if selfHints.isEmpty { return true }
                    let fromLower = msg.from.lowercased()
                    return !selfHints.contains(where: { fromLower.contains($0) })
                })
            } catch {}
        }

        // 2. Export Outlook recent sent + inbox if connected
        if let outAcct = outlookAccount, !outAcct.isEmpty {
            var outlookSent: [GmailRecentMessage] = []
            var outlookInbox: [GmailRecentMessage] = []
            do {
                outlookSent = try await OutlookSender.shared.recentMessages(
                    folder: "SentItems",
                    sinceDays: 14,
                    limit: 80,
                    direction: "outbound"
                )
                allSent.append(contentsOf: outlookSent)
            } catch {}
            do {
                let rawOutInbox = try await OutlookSender.shared.recentMessages(
                    folder: "Inbox",
                    sinceDays: 7,
                    limit: 50,
                    direction: "inbound"
                )
                outlookInbox = rawOutInbox.filter { msg in
                    let low = msg.from.lowercased()
                    return !low.contains("noreply") && !low.contains("no-reply")
                }
                allInbox.append(contentsOf: outlookInbox)
            } catch {}
            let outSentSnap = GmailSnapshot(exportedAt: iso.string(from: Date()), account: outAcct, messages: outlookSent)
            let outInboxSnap = GmailSnapshot(exportedAt: iso.string(from: Date()), account: outAcct, messages: outlookInbox)
            await writeSnapshot(outSentSnap, to: Self.sentSnapshotURL.deletingLastPathComponent().appendingPathComponent("recent-outlook-sent.json"))
            await writeSnapshot(outInboxSnap, to: Self.inboxSnapshotURL.deletingLastPathComponent().appendingPathComponent("recent-outlook-inbox.json"))
        }

        allSent.sort { $0.timestamp > $1.timestamp }
        allInbox.sort { $0.timestamp > $1.timestamp }

        let combinedLabel = [gmailAccount, outlookAccount].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " + ")
        if !allSent.isEmpty {
            let snapshot = GmailSnapshot(
                exportedAt: iso.string(from: Date()),
                account: combinedLabel,
                messages: Array(allSent.prefix(160))
            )
            await writeSnapshot(snapshot, to: Self.sentSnapshotURL)
        }
        if !allInbox.isEmpty {
            let snapshot = GmailSnapshot(
                exportedAt: iso.string(from: Date()),
                account: combinedLabel,
                messages: Array(allInbox.prefix(90))
            )
            await writeSnapshot(snapshot, to: Self.inboxSnapshotURL)
        }
        return (allSent.count, allInbox.count)
    }

    private func writeSnapshot(_ snapshot: GmailSnapshot, to url: URL) async {
        await Task.detached(priority: .utility) {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted]
            if let data = try? enc.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }.value
    }

    private func runReconcilerScript() async -> String {
        let script = Self.reconcileScriptPath
        guard FileManager.default.fileExists(atPath: script) else { return "no script" }
        return await Task.detached(priority: .utility) {
            Self.runReconcilerScriptSync(script)
        }.value
    }

    private nonisolated static func runReconcilerScriptSync(_ script: String) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [script]
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            return ""
        }

        final class OutBox: @unchecked Sendable { var data = Data() }
        let outBox = OutBox()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = pipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        if done.wait(timeout: .now() + 180.0) == .timedOut {
            let pid = proc.processIdentifier
            proc.terminate()
            if done.wait(timeout: .now() + 2.0) == .timedOut, pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
            return "timeout"
        }
        _ = readGroup.wait(timeout: .now() + 2.0)
        return String(data: outBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

extension Notification.Name {
    static let v2RequestManualNotionSync = Notification.Name("taskBoardV2RequestManualNotionSync")
}
#endif
