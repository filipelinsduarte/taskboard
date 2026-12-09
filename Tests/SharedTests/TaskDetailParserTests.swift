import Foundation
import XCTest
@testable import Shared

final class TaskDetailParserTests: XCTestCase {
    func testNorthstarSeparatesCurrentInstructionsFromDatedHistory() throws {
        let action = try fixture("Northstar")
        XCTAssertEqual(action.action, "Approve the export review and remaining publication schedule")
        XCTAssertEqual(action.take.count, 3)
        XCTAssertEqual(action.steps.count, 4)
        XCTAssertTrue(action.steps[3].hasPrefix("Cite "))
        XCTAssertEqual(action.history.map(\.title), ["Tracker update", "Previous proposed action", "Tracker update", "Previous proposed action"])
        XCTAssertEqual(action.history.map(\.dateLabel), [
            "17 Nov 2026, 09:40", "17 Nov 2026, 09:40", "16 Nov 2026, 09:35", "16 Nov 2026, 09:35"
        ])
        XCTAssertTrue(action.history[0].paragraphs.contains("Review the attribution export"))
        XCTAssertFalse(action.history.flatMap(\.paragraphs).joined().contains("Nothing sent by the tracker"))
        XCTAssertNil(action.email)
    }

    func testAcmeStaffKeepsInstructionsAndSplitsLongStepAtFirstClause() throws {
        let action = try fixture("AcmeStaff")
        XCTAssertEqual(action.action, "Approve the US and UK release and redirect checks")
        XCTAssertEqual(action.take.count, 2)
        XCTAssertEqual(action.steps.count, 4)
        XCTAssertTrue(action.history.isEmpty)
        let step = TaskDetailText.step(action.steps[1])
        XCTAssertEqual(step.lead, "Check production first.")
        XCTAssertTrue(step.body.hasPrefix("Publish any pending rewrites"))
        XCTAssertTrue(TaskDetailText.step("- Open both indexes.").body.isEmpty)
    }

    func testBeaconCareKeepsSlackDraftBodyEditableAndOutOfChecklist() throws {
        let action = try fixture("BeaconCare")
        XCTAssertEqual(action.action, "Hold until 23 Nov 2026, then send")
        XCTAssertTrue(action.steps.isEmpty)
        XCTAssertNil(action.email)
        XCTAssertEqual(action.slack?.destination, "Jordan Ellis, Slack #team-beaconcare")
        XCTAssertTrue(action.slack?.body.hasPrefix("Hey Jordan,\nCould Casey") == true)
        XCTAssertFalse(action.slack?.body.contains("Prepared by TaskBoard Brain") == true)
    }

    func testSlackHeadersAndOriginRouteToSlackWithoutEatingNextSteps() throws {
        for (header, destination) in [
            ("Slack: Team / #launch", "Team / #launch"),
            ("**Channel:** #launch", "#launch"),
            ("#launch", "#launch"),
            ("DM Sam", "Sam")
        ] {
            let action = try XCTUnwrap(ProposedAction.parse("""
            Action: Share the launch update
            \(header)
            The checklist is ready.
            Evidence: wording inside the message.

            Next steps:
            1. Wait for feedback.
            """))
            XCTAssertEqual(action.slack?.destination, destination)
            XCTAssertEqual(action.slack?.body, "The checklist is ready.\nEvidence: wording inside the message.")
            XCTAssertEqual(action.steps, ["1. Wait for feedback."])
            XCTAssertNil(action.email)
        }
        var task = TodoItem(title: "Launch update", source: "Slack")
        task.origin = .slack
        task.proposedAction = "Action: Share an update\nThe checklist is ready."
        XCTAssertEqual(task.structuredAction?.slack?.body, "The checklist is ready.")
        XCTAssertTrue(task.hasMessageDraft)
        task.proposedAction = "Action: Check messages\n1. Open the launch channel."
        XCTAssertNil(task.structuredAction?.slack)
        XCTAssertFalse(task.hasMessageDraft)
    }

    func testSlackSubjectInAnEmailStaysEmailAndNamedSlackRecipientsStayDestinations() throws {
        let email = try XCTUnwrap(ProposedAction.parse("""
        To: sam@example.com
        Subject: Slack onboarding
        Please review the guide.
        """))
        XCTAssertNotNil(email.email)
        XCTAssertNil(email.slack)
        let slack = try XCTUnwrap(ProposedAction.parse("""
        To: #launch
        The checklist is ready.
        """, slackSource: true))
        XCTAssertEqual(slack.slack?.destination, "#launch")
        XCTAssertEqual(slack.slack?.body, "The checklist is ready.")
    }

    func testSlackSourcedTaskWithExplicitEmailDraftParsesAsEmail() throws {
        var task = TodoItem(title: "Studio 19 (Sam Silva): Tell Sam tracking is fixed", source: "Slack")
        task.origin = .slack
        task.proposedAction = """
        To: Sam Silva <r.silva@studio19.example>
        Subject: Re: Your Acme Analytics trial for Studio 19
        Hi Sam,
        Quick update: tracking is now working for Studio 19.
        Thanks,
        Alex
        Next steps:
        Email reply draft in the trial thread:
        """
        let action = try XCTUnwrap(task.structuredAction)
        XCTAssertNil(action.slack)
        let email = try XCTUnwrap(action.email)
        XCTAssertEqual(email.to, "r.silva@studio19.example")
        XCTAssertEqual(email.displayTo, "Sam Silva <r.silva@studio19.example>")
        XCTAssertEqual(email.subject, "Re: Your Acme Analytics trial for Studio 19")
        XCTAssertEqual(email.body, "Hi Sam,\n\nQuick update: tracking is now working for Studio 19.\n\nThanks,\nAlex")

        // Ensure "Channel: Email" before an email draft doesn't hijack parsing into Slack
        let channelEmail = try XCTUnwrap(ProposedAction.parse("""
        Channel: Email
        To: alex@example.com
        Subject: Quick check
        Hi Alex,
        Just checking in.
        """, slackSource: true))
        XCTAssertNotNil(channelEmail.email)
        XCTAssertNil(channelEmail.slack)
    }

    func testLegacySourceLabelsAndGmailHosts() {
        var item = TodoItem(title: "Review", source: "Gmail", urlString: "https://mail.google.com/mail/")
        XCTAssertEqual(item.displayOrigin, .email)
        XCTAssertTrue(item.isGmailBacked)
        item.source = "Email"
        item.urlString = "https://mail.google.com.example.org/"
        XCTAssertEqual(item.displayOrigin, .email)
        XCTAssertFalse(item.isGmailBacked)
        item.source = "Claude Code"
        XCTAssertEqual(item.displayOrigin, .claude)
        item.origin = .notion
        XCTAssertEqual(item.displayOrigin, .notion)
    }

    func testTaskSourceAcceptsSlackDeepLinksAndRejectsCredentialedURLs() throws {
        var input = TaskInput(title: "Reply on Slack")
        input.sourceURL = "slack://channel?team=T123&id=C456"
        XCTAssertEqual(try input.validated().sourceURL, input.sourceURL)
        XCTAssertEqual(SlackDraft.sourceLink(input.sourceURL)?.absoluteString, input.sourceURL)
        input.sourceURL = "slack://user:password@channel?team=T123&id=C456"
        XCTAssertThrowsError(try input.validated())
        XCTAssertNil(SlackDraft.sourceLink("https://workspace.slack.com.example.org/"))
    }

    func testEmailSpacingReachesMimeAndKeepsWrappedLinesListsAndSignOffs() throws {
        let draft = try XCTUnwrap(EmailDraft.parse("""
        To: sam@example.com
        Subject: Review
        Hi Sam,
        The first paragraph wraps
        here and ends.
        Here is the second paragraph.
        • Check the numbers
        - Review the notes
        1. Reply on Friday
        Please let me know.
        Um abraço,
        Alex
        """))
        let expected = """
        Hi Sam,

        The first paragraph wraps
        here and ends.

        Here is the second paragraph.

        • Check the numbers
        - Review the notes
        1. Reply on Friday

        Please let me know.

        Um abraço,
        Alex
        """
        XCTAssertEqual(draft.body, expected)
        XCTAssertEqual(EmailDraft.parse("Subject: Review\n" + draft.body)?.body, expected)
        XCTAssertEqual(EmailDraft.parse("Subject: Review\nHi Sam,\nAll good.\nThanks,\nAlex")?.body,
                       "Hi Sam,\n\nAll good.\n\nThanks,\nAlex")
        XCTAssertEqual(EmailDraft.parse("Subject: Revisão\nOlá João,\nSegue a revisão.")?.body,
                       "Olá João,\n\nSegue a revisão.")
        let message = try GmailMessage(draft: draft, from: GmailIdentity.preferredFrom)
        let mime = message.mime(reply: nil, at: Date(timeIntervalSince1970: 0))
        let payload = try XCTUnwrap(mime.components(separatedBy: "\r\n\r\n").last)
        let bytes = try XCTUnwrap(Data(base64Encoded: payload, options: .ignoreUnknownCharacters))
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), expected.replacingOccurrences(of: "\n", with: "\r\n"))
    }

    func testEvidenceLinksAndHistoryOrder() throws {
        let action = try XCTUnwrap(ProposedAction.parse("""
        Action: Verify the link
        Evidence: See [source](https://example.com/reports/brief?q=hello).
        Update 16 Nov 2026, 09:35 (tracker): Previous.
        Update 20 Nov 2026, 13:05 (tracker): Latest.
        """))
        XCTAssertTrue(action.steps.isEmpty)
        XCTAssertEqual(action.history.prefix(2).map(\.paragraphs), [["Latest."], ["Previous."]])
        let evidence = try XCTUnwrap(action.history.last)
        XCTAssertEqual(evidence.title, "Evidence")
        let links = TaskDetailText.links(in: evidence.paragraphs[0])
        XCTAssertEqual(links.text, "See source.")
        XCTAssertEqual(links.urls.map(\.absoluteString), ["https://example.com/reports/brief?q=hello"])
        XCTAssertEqual(links.urls.map(TaskDetailText.linkLabel), ["example.com/reports/brief"])
    }

    func testHistoryDoesNotConsumeDraftParagraphsOrCurrentSteps() throws {
        let action = try XCTUnwrap(ProposedAction.parse("""
        Evidence: Review notes
        Action: Send the recap
        Check the numbers first.
        To: Sam
        Subject: Recap

        Evidence: The draft starts here.
        See the notes.

        Update 20 Nov 2026, 13:05 (tracker): Older draft approved.
        """))
        XCTAssertEqual(action.action, "Send the recap")
        XCTAssertEqual(action.steps, ["Check the numbers first."])
        XCTAssertEqual(action.email?.body, "Evidence: The draft starts here.\n\nSee the notes.")
        XCTAssertEqual(action.history.map(\.title), ["Tracker update", "Evidence"])
    }

    func testRawAndMarkdownURLsRetainTheirExactTargets() {
        let content = TaskDetailText.links(in: "See https://example.com/a_(b), [the brief](https://example.org/brief).")
        XCTAssertEqual(content.text, "See the linked page, the brief.")
        XCTAssertEqual(content.urls.map(\.absoluteString), ["https://example.com/a_(b)", "https://example.org/brief"])
    }

    func testLongStepWrapsAtSentenceBoundaryWhenPossible() throws {
        let action = try fixture("Northstar")
        let body = TaskDetailText.step(action.steps[2]).body
        let blocks = TaskDetailText.readableBlocks(body)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertTrue(blocks[0].hasSuffix("3 Dec."))
        XCTAssertTrue(blocks[1].hasPrefix("Verify pricing"))
        XCTAssertEqual(blocks.joined(separator: " "), body)
    }

    private func fixture(_ name: String) throws -> ProposedAction {
        let file = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "txt"))
        return try XCTUnwrap(ProposedAction.parse(String(contentsOf: file, encoding: .utf8)))
    }
}
