#if os(macOS)
import AppKit
import Observation
import Shared
import SwiftUI

@MainActor
@Observable
final class V2DeepLinkRouter {
    static let shared = V2DeepLinkRouter()

    private(set) var pendingTaskID: String?
    private(set) var pendingNonce = 0
    private var lastHandledID: String?
    private var lastHandledAt: Date?

    @discardableResult
    func handle(url: URL) -> Bool {
        guard let taskID = TaskSessionRoute.task.id(from: url) else { return false }
        let now = Date()
        if lastHandledID == taskID, let lastHandledAt, now.timeIntervalSince(lastHandledAt) < 0.25 {
            return true
        }
        lastHandledID = taskID
        lastHandledAt = now
        pendingTaskID = taskID
        pendingNonce += 1
        return true
    }

    func consumePendingTaskID() -> String? {
        defer { pendingTaskID = nil }
        return pendingTaskID
    }
}

@MainActor
final class V2AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        var handled = false
        for url in urls {
            if V2DeepLinkRouter.shared.handle(url: url) {
                handled = true
            }
        }
        if handled {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}

@main
struct TaskBoardV2App: App {
    @NSApplicationDelegateAdaptor(V2AppDelegate.self) private var appDelegate
    @AppStorage(V2ThemeMode.storageKey) private var themeRaw = V2ThemeMode.light.rawValue
    @AppStorage("taskBoardV2SidebarVisible") private var sidebarVisible = true

    init() {
        if CommandLine.arguments.contains("--selftest-draft-meta") {
            let metaFailures = V2DraftModel.selfTestMetaStripping()
            if metaFailures.isEmpty {
                print("PASS: V2DraftModel.selfTestMetaStripping (email + slack fixtures)")
            } else {
                for failure in metaFailures {
                    print("FAIL: \(failure)")
                }
            }
            let statusFailures = V2LiveStatusParser.selfTestStatusAndQuestions()
            if statusFailures.isEmpty {
                print("PASS: V2LiveStatusParser.selfTestStatusAndQuestions (agent_question options + status lines + stalled)")
            } else {
                for failure in statusFailures {
                    print("FAIL: \(failure)")
                }
            }
            let ctaFlagFailures = V2ActionClassifier.selfTestDerivedCTAAndFlags()
            if ctaFlagFailures.isEmpty {
                print("PASS: V2ActionClassifier.selfTestDerivedCTAAndFlags (derived CTA + flags + proposals)")
            } else {
                for failure in ctaFlagFailures {
                    print("FAIL: \(failure)")
                }
            }
            let contactFailures = V2ContactIndex.selfTestRankingAndTokenising()
            if contactFailures.isEmpty {
                print("PASS: V2ContactIndex.selfTestRankingAndTokenising (ranking + exclusions + tokenising)")
            } else {
                for failure in contactFailures {
                    print("FAIL: \(failure)")
                }
            }
            let plainTextFailures = V2PlainText.selfTest()
            if plainTextFailures.isEmpty {
                print("PASS: V2PlainText.selfTest (jargon -> plain + shortcodes & unicode escapes -> emoji + no banned words + draft body untouched)")
            } else {
                for failure in plainTextFailures {
                    print("FAIL: \(failure)")
                }
            }
            let keychainFailures = V2Keychain.selfTestFallback()
            if keychainFailures.isEmpty {
                print("PASS: V2Keychain.selfTestFallback (secitem hit + security CLI fallback + miss)")
            } else {
                for failure in keychainFailures {
                    print("FAIL: \(failure)")
                }
            }
            let outboxFailures = V2DecisionOutbox.selfTestPersistenceAndDelivery()
            if outboxFailures.isEmpty {
                print("PASS: V2DecisionOutbox.selfTestPersistenceAndDelivery (disk persistence + relaunch recovery + delivery state)")
            } else {
                for failure in outboxFailures {
                    print("FAIL: \(failure)")
                }
            }
            let livePersistFailures = V2LiveSessionsStore.selfTestPersistence()
            if livePersistFailures.isEmpty {
                print("PASS: V2LiveSessionsStore.selfTestPersistence (Agent review survives close/reopen offline + clearReview persists)")
            } else {
                for failure in livePersistFailures {
                    print("FAIL: \(failure)")
                }
            }
            let chatRoutingFailures = V2GeminiChatService.selfTestCardChatRouting()
            if chatRoutingFailures.isEmpty {
                print("PASS: V2GeminiChatService.selfTestCardChatRouting (fast routing for HTML/report feedback + delegation safeguard + live tool lookups)")
            } else {
                for failure in chatRoutingFailures {
                    print("FAIL: \(failure)")
                }
            }
            let chatStoreFailures = V2CardChatStore.selfTestDraftsAndPersistence()
            if chatStoreFailures.isEmpty {
                print("PASS: V2CardChatStore.selfTestDraftsAndPersistence (shared per-card draft + disk persistence across restart)")
            } else {
                for failure in chatStoreFailures {
                    print("FAIL: \(failure)")
                }
            }
            let usageFailures = V2SubscriptionUsageScanner.selfTestParsing()
            if usageFailures.isEmpty {
                print("PASS: V2SubscriptionUsageScanner.selfTestParsing (Codex quota/credits + token/model formatting)")
            } else {
                for failure in usageFailures {
                    print("FAIL: \(failure)")
                }
            }
            let markdownFailures = V2RichMarkdownParser.selfTest()
            if markdownFailures.isEmpty {
                print("PASS: V2RichMarkdownParser.selfTest (pipe & middot tables + bold repair + relative links)")
            } else {
                for failure in markdownFailures {
                    print("FAIL: \(failure)")
                }
            }
            let cleanPlanFailures = V2StructuredPlanParser.selfTestCleanPlans()
            if cleanPlanFailures.isEmpty {
                print("PASS: V2StructuredPlanParser.selfTestCleanPlans (Vortex noise stripping & dedupe + Distribution draft/table/links/questions)")
            } else {
                for failure in cleanPlanFailures {
                    print("FAIL: \(failure)")
                }
            }
            let boardCtxFailures = V2BoardContextBuilder.selfTest()
            if boardCtxFailures.isEmpty {
                print("PASS: V2BoardContextBuilder.selfTest (voice-dictation & fuzzy client resolution)")
            } else {
                for failure in boardCtxFailures {
                    print("FAIL: \(failure)")
                }
            }
            let placeholderFailures = V2PlaceholderTemplate.selfTest()
            if placeholderFailures.isEmpty {
                print("PASS: V2PlaceholderTemplate.selfTest (Marco 9-slot extraction + duplicate slots + live substitution + Send unlock)")
            } else {
                for failure in placeholderFailures {
                    print("FAIL: \(failure)")
                }
            }
            let proposalFailures = V2ProposalSummaryExtractor.selfTest()
            if proposalFailures.isEmpty {
                print("PASS: V2ProposalSummaryExtractor.selfTest (Distribution + Northstar + MMG proposal/idea extraction)")
            } else {
                for failure in proposalFailures {
                    print("FAIL: \(failure)")
                }
            }
            let learningCtxFailures = BrainContextPack.selfTestLearningInjection()
            if learningCtxFailures.isEmpty {
                print("PASS: BrainContextPack.selfTestLearningInjection (Play Quiz + all Taste Lab domains + Founder DNA + Chat rules + Hard Rule #30 zero truncation)")
            } else {
                for failure in learningCtxFailures {
                    print("FAIL: \(failure)")
                }
            }
            let outlookFailures = OutlookSender.selfTest()
            if outlookFailures.isEmpty {
                print("PASS: OutlookSender.selfTest (OAuth callback state + AADSTS classifier + Graph sendMail payload + address match)")
            } else {
                for failure in outlookFailures {
                    print("FAIL: \(failure)")
                }
            }
            let agentMapperFailures = V2AgentTaskMapper.selfTest()
            if agentMapperFailures.isEmpty {
                print("PASS: V2AgentTaskMapper.selfTest (agent task ownership routing + relative age labels)")
            } else {
                for failure in agentMapperFailures {
                    print("FAIL: \(failure)")
                }
            }
            let createAgentFailures = V2CreateAgentBuilderService.selfTest()
            if createAgentFailures.isEmpty {
                print("PASS: V2CreateAgentBuilderService.selfTest (conversational agent JSON blueprint extraction + slug)")
            } else {
                for failure in createAgentFailures {
                    print("FAIL: \(failure)")
                }
            }
            let agentInsightsFailures = V2AgentInsightsSnapshot.selfTest()
            if agentInsightsFailures.isEmpty {
                print("PASS: V2AgentInsightsSnapshot.selfTest (model normalization + provider icon mapping)")
            } else {
                for failure in agentInsightsFailures {
                    print("FAIL: \(failure)")
                }
            }
            let projectsFailures = V2ProjectsStore.selfTest()
            if projectsFailures.isEmpty {
                print("PASS: V2ProjectsStore.selfTest (autonomy overrides + task routing + JSON round-trip + project blueprint extraction)")
            } else {
                for failure in projectsFailures {
                    print("FAIL: \(failure)")
                }
            }
            let allPassed = metaFailures.isEmpty && statusFailures.isEmpty && ctaFlagFailures.isEmpty && contactFailures.isEmpty && plainTextFailures.isEmpty && keychainFailures.isEmpty && outboxFailures.isEmpty && livePersistFailures.isEmpty && chatRoutingFailures.isEmpty && chatStoreFailures.isEmpty && usageFailures.isEmpty && markdownFailures.isEmpty && cleanPlanFailures.isEmpty && boardCtxFailures.isEmpty && placeholderFailures.isEmpty && proposalFailures.isEmpty && learningCtxFailures.isEmpty && outlookFailures.isEmpty && agentMapperFailures.isEmpty && createAgentFailures.isEmpty && agentInsightsFailures.isEmpty && projectsFailures.isEmpty
            fflush(stdout)
            Foundation.exit(allPassed ? 0 : 1)
        }
        if CommandLine.arguments.contains("--selftest-keychain") {
            let exitCode = V2Keychain.runSelfTestCLI()
            fflush(stdout)
            Foundation.exit(exitCode)
        }
        if CommandLine.arguments.contains("--selftest-gmail-ready") {
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                let acct = V2ConnectionsHelper.readGmailConnectedAccount()
                guard let acct else {
                    print("FAIL: Gmail not connected in preferences")
                    return
                }
                do {
                    let rawAliases = try await GmailSender.shared.aliases(forceRefresh: true)
                    let verified = GmailIdentity.choices(rawAliases)
                    let hasPreferred = verified.contains { $0.caseInsensitiveCompare(GmailIdentity.preferredFrom) == .orderedSame }
                    if hasPreferred {
                        print("PASS: Gmail direct-send ready (account=\(acct), verified_aliases=\(verified))")
                        box.code = 0
                    } else {
                        print("FAIL: Preferred alias \(GmailIdentity.preferredFrom) not verified (found=\(verified))")
                    }
                } catch {
                    print("FAIL: GmailSender.shared.aliases error: \(error.localizedDescription)")
                }
            }
            let deadline = Date().addingTimeInterval(20)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if CommandLine.arguments.contains("--sync-notion-now") {
            let sem = DispatchSemaphore(value: 0)
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            Task { @MainActor in
                defer { sem.signal() }
                guard let token = V2Keychain.read(service: V2Keychain.notionService, account: V2Keychain.notionAccount),
                      !token.isEmpty else {
                    print("ERROR: Notion token not found in Keychain")
                    box.code = 1
                    return
                }
                do {
                    let store = try TaskStore.openLive()
                    let sync = NotionSyncService(trace: { line in print(line) })
                    try await sync.sync(store: store, token: token)
                    let msg = try NotionSyncState.successMessage(store: store)
                    try store.setState(NotionSyncState.status, msg)
                    print("SYNC OK: \(msg)")
                    box.code = 0
                } catch {
                    print("SYNC ERROR: \(error.localizedDescription)")
                    box.code = 1
                }
            }
            let deadline = Date().addingTimeInterval(360)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if CommandLine.arguments.contains("--selftest-chief") {
            let chiefFailures = V2ChiefSelfTest.run()
            if chiefFailures.isEmpty {
                print("PASS: V2ChiefSelfTest (assignment parse + page id validation + json decode + classifier)")
            } else {
                for failure in chiefFailures {
                    print("FAIL: \(failure)")
                }
            }
            fflush(stdout)
            Foundation.exit(chiefFailures.isEmpty ? 0 : 1)
        }
        if CommandLine.arguments.contains("--selftest-learning-live") {
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                let store = V2LearningStore()
                await store.refresh()
                if let err = store.errorMessage {
                    print("FAIL: V2LearningStore.refresh error: \(err)")
                    box.code = 1
                } else if store.questions.isEmpty {
                    print("FAIL: V2LearningStore.refresh returned 0 questions")
                    box.code = 1
                } else {
                    print("PASS: V2LearningStore live Brain host sync (questions=\(store.questions.count), pending=\(store.counts.pending), answered=\(store.counts.answered), rank=Lv\(store.currentRank.level) \(store.currentRank.title), xp=\(store.totalXP))")
                    box.code = 0
                }
                sem.signal()
            }
            let deadline = Date().addingTimeInterval(15)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if CommandLine.arguments.contains("--reconcile-manual-actions") {
            final class ExitBox: @unchecked Sendable { var code: Int32 = 0 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                let result = await V2ActivityReconciler.shared.exportSentAndReconcile(triggerBoardRefresh: false)
                print("RECONCILE: exported_gmail_sent=\(result.exportedCount) exported_gmail_inbox=\(result.inboxCount)")
                if !result.reconcileOutput.isEmpty {
                    print(result.reconcileOutput)
                }
                box.code = 0
                sem.signal()
            }
            let deadline = Date().addingTimeInterval(210)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--gmail-search"), idx + 1 < CommandLine.arguments.count {
            let query = CommandLine.arguments[idx + 1]
            var limit = 15
            if let lIdx = CommandLine.arguments.firstIndex(of: "--limit"), lIdx + 1 < CommandLine.arguments.count,
               let parsed = Int(CommandLine.arguments[lIdx + 1]) {
                limit = max(1, min(parsed, 50))
            }
            struct SearchOut: Encodable {
                let ok: Bool
                let via: String
                let query: String
                let count: Int
                let messages: [GmailSearchHit]
                let error: String?
            }
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                let enc = JSONEncoder()
                do {
                    let hits = try await GmailSender.shared.searchMessages(query: query, limit: limit)
                    let payload = SearchOut(ok: true, via: "taskboard-keychain", query: query, count: hits.count, messages: hits, error: nil)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
                        print(str)
                    }
                    box.code = 0
                } catch {
                    let payload = SearchOut(ok: false, via: "taskboard-keychain", query: query, count: 0, messages: [], error: error.localizedDescription)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
                        print(str)
                    }
                    box.code = 1
                }
            }
            let deadline = Date().addingTimeInterval(35)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--gmail-thread"), idx + 1 < CommandLine.arguments.count {
            let threadID = CommandLine.arguments[idx + 1]
            struct ThreadOut: Encodable {
                let ok: Bool
                let via: String
                let threadId: String
                let message_count: Int
                let messages: [GmailFullMessage]
                let error: String?
            }
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                let enc = JSONEncoder()
                do {
                    let msgs = try await GmailSender.shared.fullThread(threadID: threadID)
                    let payload = ThreadOut(ok: true, via: "taskboard-keychain", threadId: threadID, message_count: msgs.count, messages: msgs, error: nil)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
                        print(str)
                    }
                    box.code = 0
                } catch {
                    let payload = ThreadOut(ok: false, via: "taskboard-keychain", threadId: threadID, message_count: 0, messages: [], error: error.localizedDescription)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
                        print(str)
                    }
                    box.code = 1
                }
            }
            let deadline = Date().addingTimeInterval(35)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if CommandLine.arguments.contains("--selftest-outlook-ready") {
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                guard let acct = OutlookSender.shared.account else {
                    print("NOT CONNECTED: Outlook (team@example.com) is not connected yet. Open Settings -> Connections -> Outlook to sign in.")
                    return
                }
                do {
                    let verified = try await OutlookSender.shared.testConnection()
                    print("PASS: Outlook Microsoft Graph ready (account=\(verified), mode=\(OutlookSender.shared.authMode.rawValue))")
                    box.code = 0
                } catch {
                    print("FAIL: Outlook connection check failed for \(acct): \(error.localizedDescription)")
                }
            }
            let deadline = Date().addingTimeInterval(20)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--outlook-search"), idx + 1 < CommandLine.arguments.count {
            let query = CommandLine.arguments[idx + 1]
            var limit = 15
            if let lIdx = CommandLine.arguments.firstIndex(of: "--limit"), lIdx + 1 < CommandLine.arguments.count,
               let parsed = Int(CommandLine.arguments[lIdx + 1]) {
                limit = max(1, min(parsed, 50))
            }
            struct SearchOut: Encodable {
                let ok: Bool
                let via: String
                let account: String?
                let query: String
                let count: Int
                let messages: [GmailSearchHit]
                let error: String?
            }
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                let enc = JSONEncoder()
                do {
                    let hits = try await OutlookSender.shared.searchMessages(query: query, limit: limit)
                    let payload = SearchOut(ok: true, via: "taskboard-outlook-keychain", account: OutlookSender.shared.account, query: query, count: hits.count, messages: hits, error: nil)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) { print(str) }
                    box.code = 0
                } catch {
                    let payload = SearchOut(ok: false, via: "taskboard-outlook-keychain", account: OutlookSender.shared.account, query: query, count: 0, messages: [], error: error.localizedDescription)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) { print(str) }
                    box.code = 1
                }
            }
            let deadline = Date().addingTimeInterval(35)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--outlook-thread"), idx + 1 < CommandLine.arguments.count {
            let convID = CommandLine.arguments[idx + 1]
            struct ThreadOut: Encodable {
                let ok: Bool
                let via: String
                let account: String?
                let threadId: String
                let message_count: Int
                let messages: [GmailFullMessage]
                let error: String?
            }
            final class ExitBox: @unchecked Sendable { var code: Int32 = 1 }
            let box = ExitBox()
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                defer { sem.signal() }
                let enc = JSONEncoder()
                do {
                    let msgs = try await OutlookSender.shared.fullThread(conversationID: convID)
                    let payload = ThreadOut(ok: true, via: "taskboard-outlook-keychain", account: OutlookSender.shared.account, threadId: convID, message_count: msgs.count, messages: msgs, error: nil)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) { print(str) }
                    box.code = 0
                } catch {
                    let payload = ThreadOut(ok: false, via: "taskboard-outlook-keychain", account: OutlookSender.shared.account, threadId: convID, message_count: 0, messages: [], error: error.localizedDescription)
                    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) { print(str) }
                    box.code = 1
                }
            }
            let deadline = Date().addingTimeInterval(35)
            while sem.wait(timeout: .now() + 0.05) == .timedOut && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            fflush(stdout)
            Foundation.exit(box.code)
        }
        V2DecisionOutbox.shared.resumePending()
        V2ContactIndex.shared.loadCacheAndScheduleRefresh()
        let mainTaskBoardRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "dev.taskboard.app")
            .isEmpty
        if !mainTaskBoardRunning {
            V2ActivityReconciler.shared.startScheduledReconciliation()
        }
    }

    private var themeMode: V2ThemeMode {
        V2ThemeMode(rawValue: themeRaw) ?? .light
    }

    private var windowTitle: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "TaskBoard v2"
    }

    var body: some Scene {
        Window(windowTitle, id: "board") {
            V2BoardView(deepLinkRouter: V2DeepLinkRouter.shared)
                .frame(minWidth: 1100, minHeight: 640)
                .preferredColorScheme(themeMode.colorScheme)
                .animation(V2Theme.snappy, value: themeRaw)
                .background(V2WindowConfigurator(themeMode: themeMode))
                .environment(\.openURL, OpenURLAction { url in
                    V2PlainText.isAllowedAppURL(url) ? .systemAction : .discarded
                })
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    NotificationCenter.default.post(name: .v2ShowSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            CommandGroup(replacing: .sidebar) {
                Button(sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    withAnimation(V2Theme.snappy) {
                        sidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
            }
            CommandGroup(after: .toolbar) {
                Button("Ask Chief of Staff") {
                    NotificationCenter.default.post(name: .v2ShowChief, object: nil)
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("Connections...") {
                    NotificationCenter.default.post(name: .v2ShowConnections, object: nil)
                }
                .keyboardShortcut("k", modifiers: [.command, .option])

                Divider()

                Menu("Theme") {
                    Picker("Theme", selection: $themeRaw) {
                        ForEach(V2ThemeMode.allCases) { mode in
                            Text(mode.menuLabel).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            CommandGroup(after: .help) {
                Button("Copy speed report") {
                    let summary = V2Perf.shared.summaryText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                }
            }
        }
    }
}

/// Applies the TaskBoard Brain chrome directly to the hosting NSWindow:
/// transparent titlebar, hidden title, fullSizeContentView, no toolbar, and adaptive appearance.
private struct V2WindowConfigurator: NSViewRepresentable {
    let themeMode: V2ThemeMode

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view.window)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(view.window)
        }
    }

    private func configure(_ window: NSWindow?) {
        let targetAppearance = themeMode.nsAppearance
        if NSApp.appearance?.name != targetAppearance?.name {
            NSApp.appearance = targetAppearance
        }
        guard let window else { return }
        if window.appearance?.name != targetAppearance?.name {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.allowsImplicitAnimation = true
                window.appearance = targetAppearance
                window.backgroundColor = V2Theme.windowNSColor
            }
        } else {
            window.backgroundColor = V2Theme.windowNSColor
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.toolbar = nil
        window.isOpaque = true
    }
}
#else
@main
struct TaskBoardV2App {
    static func main() {
        print("TaskBoard v2 requires macOS.")
    }
}
#endif
