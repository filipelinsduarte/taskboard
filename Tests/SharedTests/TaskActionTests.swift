import Foundation
import XCTest
@testable import Shared

final class TaskActionTests: XCTestCase {
    func testEmailDraftHeadersAndInformalGreeting() throws {
        let body = "Hey Sam,\n\nCan you confirm the handoff?\n\nThanks,\nAlex"
        let draft = try XCTUnwrap(EmailDraft.parse("To: Sam <sam@example.com>\nSubject: Handoff & timing\n\n" + body))
        XCTAssertEqual(draft.to, "sam@example.com")
        XCTAssertEqual(draft.subject, "Handoff & timing")
        XCTAssertEqual(draft.body, body)
        let url = try XCTUnwrap(draft.url)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.last?.value, body)
        XCTAssertEqual(EmailDraft.parse("Email sam@example.com\n\n" + body)?.body, body)
        XCTAssertEqual(EmailDraft.parse("mailto:sam@example.com?subject=Hello&body=Hey%20Sam")?.body, "Hey Sam")
        XCTAssertNil(EmailDraft.parse("Follow up with sam@example.com about the handoff."))
        XCTAssertNil(EmailDraft.parse("Send the reminder."))
    }

    func testEmailDraftWithMultipleRecipientsOrOnlyRecipientName() throws {
        let group = try XCTUnwrap(EmailDraft.parse("""
        **To:** Sam <sam+work@example.com>, Taylor <taylor@example.com>
        **Subject:** Project handoff

        Hey Sam and Taylor,

        The brief is ready.

        Thanks,
        Alex
        """))
        XCTAssertEqual(group.to, "sam+work@example.com,taylor@example.com")
        let url = try XCTUnwrap(group.url)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.path, group.to)
        XCTAssertEqual(EmailDraft.parse("To: Sam\nSubject: Handoff\n\nHey Sam,\n\nThanks, Alex")?.to, "")
        XCTAssertEqual(EmailDraft.parse("mailto:sam@example.com?subject=Hello%0D%0ABcc%3A%20other%40example.com")?.subject,
                       "Hello Bcc: other@example.com")
    }

    func testApprovalPersistsWaitingBadgeAndOutboxPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        let page = UUID().uuidString
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var input = TaskInput(title: "Sam")
        input.proposedAction = "Review the draft"
        try store.reconcileNotion(.init(id: page, url: nil, version: "2026-01-01T00:00:00Z",
                                        status: "To do", importID: nil, input: input),
                                  source: "test")
        let task = try XCTUnwrap(store.list().first)
        try store.approve(id: task.id, revision: task.revision, at: date)
        let reopened = try TaskStore(url: url)
        let result = try XCTUnwrap(reopened.list().first)
        XCTAssertEqual(result.todo.status, .inProgress)
        XCTAssertTrue(result.todo.isApproved)
        let intent = try XCTUnwrap(reopened.notionIntent())
        XCTAssertEqual(intent.pageID, page)
        XCTAssertEqual(intent.remoteStatus, "In progress")
        XCTAssertEqual(intent.approval?.text,
                       "Approved in Task OS 2027-01-15T08:00:00.000Z: proceed with the proposed action")
        let payload = try XCTUnwrap(intent.approval?.payload)
        XCTAssertEqual((payload["parent"] as? [String: String])?["page_id"], page.lowercased())
        let richText = payload["rich_text"] as? [[String: [String: String]]]
        XCTAssertEqual(richText?.first?["text"]?["content"], intent.approval?.text)
    }

    func testAgentFrontmatterAndRunningMatch() throws {
        let input = "---\nname: brief-builder\ndescription: >-\n  Builds briefs\n  from source material.\n---\nPrivate prompt"
        let agent = try XCTUnwrap(AgentDefinition.parse(input, filename: "brief.md", platform: "Claude", id: "fixture"))
        XCTAssertEqual(agent.name, "brief-builder")
        XCTAssertEqual(agent.role, "Builds briefs from source material.")
        XCTAssertTrue(agent.matches(platform: "Claude", agentName: "BRIEF-BUILDER"))
        XCTAssertFalse(agent.matches(platform: "Codex", agentName: "brief-builder"))
        XCTAssertFalse(agent.matches(platform: "Claude", agentName: nil))
    }
}

extension TaskActionTests {
    func testStructuredAction() throws {
        let action = try XCTUnwrap(ProposedAction.parse("""
        ## Proposed action
        **Agent's take:**
        - Confirm the deadline.
        **Action:** Email Sam
        To: Sam <sam@example.com>
        Cc: Pat <pat@example.com>
        Subject: Timing

        Please confirm Friday.
        To: this line belongs to the body
        """))
        XCTAssertEqual(action.take, ["Confirm the deadline."])
        XCTAssertEqual(action.preview, "Email Sam")
        XCTAssertEqual(action.email?.cc, "pat@example.com")
        XCTAssertEqual(action.email?.body, "Please confirm Friday.\nTo: this line belongs to the body")
        XCTAssertEqual(ProposedAction.parse("**Action:** Update report\n- Add totals")?.steps, ["- Add totals"])
        XCTAssertNil(ProposedAction.parse("## Proposed action\n"))
    }

    func testAgentProfileDetails() throws {
        let agent = try XCTUnwrap(AgentDefinition.parse(
            "---\nname: QA\ndescription: Checks releases\ntools: [Read, Grep]\nmodel: sonnet\n---\nCheck the fixtures.",
            filename: "qa.md", platform: "Claude", id: "/agents/qa.md"))
        XCTAssertEqual(agent.summary, "Checks releases\n\nCheck the fixtures.")
        XCTAssertEqual(agent.skills, ["Read", "Grep"])
        XCTAssertEqual(agent.model, "sonnet")
        XCTAssertEqual(agent.openURL?.path, "/agents/qa.md")
    }

    func testReviewCommentText() throws {
        let approval = NotionApproval(pageID: UUID().uuidString, revision: 1, at: "time", editedBody: "Revised copy")
        XCTAssertTrue(approval.text.hasSuffix("\n\nEdited email body:\nRevised copy"))
        let request = NotionApproval(pageID: approval.pageID, revision: 2, at: "time", draftRequest: true)
        XCTAssertEqual(request.text, "Draft requested in Task OS time")
    }
}

extension TaskActionTests {
    func testQueuedDraftRequestSurvivesRestartWithoutChangingStatus() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        let page = UUID().uuidString
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try store.reconcileNotion(.init(id: page, url: nil, version: "2026-01-01T00:00:00Z",
                                        status: "To do", importID: nil, input: .init(title: "MMG")),
                                  source: "test")
        let task = try XCTUnwrap(store.list().first)
        try store.requestDraft(id: task.id, revision: task.revision, at: date)
        try store.requestDraft(id: task.id, revision: task.revision, at: date.addingTimeInterval(1))
        let reopened = try TaskStore(url: url)
        XCTAssertEqual(try reopened.list().first?.todo.status, .needsMe)
        XCTAssertEqual(try reopened.notionPendingCount(), 1)
        XCTAssertNil(try reopened.notionIntent())
        XCTAssertEqual(try reopened.notionApproval()?.text, "Draft requested in Task OS 2027-01-15T08:00:00.000Z")
    }

    func testRegistryLoadsLegacyAndRichGrokProfiles() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".config/taskos")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {"agents":[{"name":"Legacy","platform":"TaskBoard Brain","role":"Monitor"},
        {"id":"rich","name":"Rich","summary":"Review tasks","responsibilities":["Triage"],
        "routines":[{"name":"Check tasks","schedule":"Daily"}],"memory":["Client preference"],
        "skills":["Draft"],"connectors":["Notion"],"recentWork":["MMG"],"chatUrl":"https://example.com/chat"}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("agents.json"))
        let agents = AgentDirectory.load(home: home)
        XCTAssertEqual(agents.first?.role, "Monitor")
        let rich = try XCTUnwrap(agents.last)
        XCTAssertEqual(rich.id, "rich")
        XCTAssertEqual(rich.platform, "TaskBoard Brain")
        XCTAssertEqual(rich.summary, "Review tasks")
        XCTAssertEqual(rich.routines.first?.schedule, "Daily")
        XCTAssertEqual(rich.memory, ["Client preference"])
        XCTAssertEqual(rich.openURL?.absoluteString, "https://example.com/chat")
    }

    func testCodexTOMLAgentSummary() throws {
        let agent = try XCTUnwrap(AgentDefinition.parse(
            "name = \"qa\"\ndescription = \"Release checks\"\nmodel = \"test-model\"\ndeveloper_instructions = '''\nRun fixture checks.\n\nReport failed assertions.\n'''",
            filename: "qa.toml", platform: "Codex", id: "/agents/qa.toml"))
        XCTAssertEqual(agent.summary, "Release checks\n\nRun fixture checks.\n\nReport failed assertions.")
        XCTAssertEqual(agent.model, "test-model")
    }
}
