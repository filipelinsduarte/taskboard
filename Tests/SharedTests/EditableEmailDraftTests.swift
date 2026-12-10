import Foundation
import XCTest
@testable import Shared

final class EditableEmailDraftTests: XCTestCase {
    func testHeadersAndBodyPreserveParagraphs() throws {
        let draft = try XCTUnwrap(ProposedAction.parse("""
            **Action:** Reply to João.
            **Cc:** "Silva, Ana" <ana@example.com>
            **Subject:** Reunião em São João
            Bcc: arquivo@example.com

            Olá, João!

            Até amanhã.
            """)?.email)
        XCTAssertEqual(draft.to, "")
        XCTAssertEqual(draft.displayCc, "\"Silva, Ana\" <ana@example.com>")
        XCTAssertEqual(draft.bcc, "arquivo@example.com")
        XCTAssertEqual(draft.subject, "Reunião em São João")
        XCTAssertEqual(draft.body, "Olá, João!\n\nAté amanhã.")
    }

    func testAddressTokensAndAliasValidation() throws {
        let input = "\"Silva, Ana\" <ana+test@example.com>, invalid, j..s@example.com; x@-example.com"
        let tokens = GmailRecipients.tokens(in: input)
        XCTAssertEqual(tokens.map { (try? GmailRecipients.parse($0)) != nil }, [true, false, false, false])
        let acceptedGmail = GmailAlias(sendAsEmail: "other@GMAIL.COM", isPrimary: false, verificationStatus: "accepted")
        let pendingAlias = GmailAlias(sendAsEmail: "pending@example.com", isPrimary: false, verificationStatus: "pending")
        XCTAssertEqual(GmailIdentity.choices([acceptedGmail, pendingAlias]), ["other@GMAIL.COM"])
        XCTAssertThrowsError(try GmailRecipients.parse("good@example.com\r\nBcc: bad@example.com"))
    }

    func testMIMEIncludesEditedSubjectAndBlindCopiesOnReply() throws {
        let draft = EmailDraft(to: "joao@example.com", subject: "Reunião em São João", body: "Olá",
                               cc: "ana@example.com", bcc: "arquivo@example.com")
        let message = try GmailMessage(draft: draft, from: GmailIdentity.preferredFrom)
        let reply = GmailReply(threadID: "abc", messageID: "<parent@example.com>", subject: "Old title", references: [])
        let mime = message.mime(reply: reply, at: .distantPast)
        XCTAssertTrue(mime.contains("Cc: ana@example.com\r\n"))
        XCTAssertTrue(mime.contains("Bcc: arquivo@example.com\r\n"))
        XCTAssertTrue(mime.contains("In-Reply-To: <parent@example.com>\r\n"))
        let subject = try XCTUnwrap(mime.components(separatedBy: "\r\n").first { $0.hasPrefix("Subject: ") })
        XCTAssertEqual(GmailMessage.decodeSubject(String(subject.dropFirst("Subject: ".count))), draft.subject)
    }

    func testDraftEditsSurviveReopenAndKeepOriginalTask() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        var input = TaskInput(title: "João")
        input.proposedAction = "To: joao@example.com\nSubject: Reunião\n\nOriginal"
        let task = try store.add(input)
        let edited = EmailDraft(to: "new@example.com", subject: "Novo assunto", body: "Até já.",
                                cc: "cc@example.com", bcc: "bcc@example.com", from: "alias@example.com")
        let saved = EmailDraftState(draft: edited)
        try store.saveEmailDraft(item: task.todo, replacing: nil, with: saved)
        let reopened = try TaskStore(url: url)
        let loaded = try XCTUnwrap(reopened.list().first)
        XCTAssertEqual(loaded.todo.emailDraftState, saved)
        XCTAssertEqual(loaded.input.proposedAction, input.proposedAction)
        XCTAssertThrowsError(try reopened.saveEmailDraft(item: loaded.todo, replacing: nil, with: nil))
        try reopened.saveEmailDraft(item: loaded.todo, replacing: saved, with: nil)
        XCTAssertNil(try store.list().first?.todo.emailDraftState)
        let dismissed = EmailDraftState(dismissed: true)
        try store.saveEmailDraft(item: loaded.todo, replacing: nil, with: dismissed)
        XCTAssertEqual(try reopened.list().first?.todo.emailDraftState, dismissed)
    }

    func testLinkedMetadataPrefillsMissingHeadersAndKeepsThreadAfterSubjectEdit() async throws {
        let api = GmailAPI(transport: { request in
            let url = try XCTUnwrap(request.url)
            let response: String
            switch url.lastPathComponent {
            case "abc":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertTrue(url.path.hasSuffix("/threads/abc"))
                XCTAssertTrue(url.query?.contains("format=metadata") == true)
                response = """
                {"messages":[{"threadId":"abc","internalDate":"2","payload":{"headers":[
                  {"name":"Subject","value":"=?UTF-8?Q?Reuni=C3=A3o?="},
                  {"name":"From","value":"Alex <alex@example.com>"},
                  {"name":"To","value":"joao@example.com"},
                  {"name":"Cc","value":"ana@example.com"},
                  {"name":"Message-ID","value":"<parent@example.com>"}
                ]}}]}
                """
            case "send":
                let data = try XCTUnwrap(request.httpBody)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
                XCTAssertEqual(payload["threadId"], "abc")
                response = #"{"id":"sent-fixture"}"#
            default:
                XCTFail("Unexpected request \(url)")
                response = "{}"
            }
            return (Data(response.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                                                                      httpVersion: nil, headerFields: nil)))
        })
        let link = try XCTUnwrap(GmailDraftLink(url: XCTUnwrap(URL(string: "https://mail.google.com/mail/u/0/#inbox/abc"))))
        let metadata = try await api.draftMetadata(for: link, token: "fixture")
        var draft = try XCTUnwrap(EmailDraft.parse("Olá, João!", linked: true))
        draft = draft.prefilled(from: metadata, ownAddresses: ["alex@example.com", GmailIdentity.preferredFrom])
        XCTAssertEqual(draft.to, "joao@example.com")
        XCTAssertEqual(draft.cc, "ana@example.com")
        XCTAssertEqual(draft.subject, "Re: Reunião")
        draft.subject = "Different title"
        let message = try GmailMessage(draft: draft, from: GmailIdentity.preferredFrom)
        let result = try await api.send(message, reply: metadata.reply, token: "fixture")
        XCTAssertEqual(result, "sent-fixture")
    }

    @MainActor
    func testConfirmationRejectsStaleEditsAndPersistsExactSentReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        var input = TaskInput(title: "João")
        input.proposedAction = "To: old@example.com\nSubject: Original\n\nOriginal body"
        let page = UUID().uuidString
        try store.reconcileNotion(.init(id: page, url: nil, version: "2026-06-01T09:00:00Z", status: "To do",
                                       importID: nil, input: input), source: "fixture")
        let task = try XCTUnwrap(store.list().first)
        let edited = EmailDraft(to: "new@example.com", subject: "Reunião amanhã", body: "Até já.",
                                cc: "cc@example.com", bcc: "bcc@example.com")
        try store.saveEmailDraft(item: task.todo, replacing: nil, with: EmailDraftState(draft: edited))
        let reviewed = try XCTUnwrap(store.list().first).todo
        let sender = RecordingEmailSender()
        let delivery = TaskEmailDelivery(sender: sender, store: store)
        let email = try await sender.prepare(edited)
        do {
            _ = try await delivery.send(email, reviewed: task.todo, revision: task.revision)
            XCTFail("An older confirmation must be rejected")
        } catch TaskStoreError.conflict {}
        XCTAssertEqual(sender.sends, 0)

        let receipt = try await delivery.send(email, reviewed: reviewed, revision: task.revision)
        let result = try XCTUnwrap(store.list().first)
        XCTAssertEqual(result.todo.emailDraftState?.receipt, receipt)
        XCTAssertEqual(receipt.to, ["new@example.com"])
        XCTAssertEqual(receipt.cc, ["cc@example.com"])
        XCTAssertEqual(receipt.bcc, ["bcc@example.com"])
        XCTAssertEqual(receipt.subject, edited.subject)
        XCTAssertEqual(result.input.status, .waiting)
        XCTAssertEqual(try store.notionIntent()?.remoteStatus, "Waiting on others")
        let comment = try XCTUnwrap(store.notionApproval()?.text)
        XCTAssertTrue(comment.contains("email to new@example.com"))
        XCTAssertFalse(comment.contains("bcc@example.com"))
        XCTAssertEqual(sender.sends, 1)

        do {
            _ = try await delivery.send(email, reviewed: result.todo, revision: result.revision)
            XCTFail("The sent card cannot be sent again")
        } catch GmailSendingError.duplicate {}
        XCTAssertEqual(sender.sends, 1)
    }

    @MainActor
    func testSlackSourcedEmailDraftAndAdHocSavedEmailDraftCanBothBeSentDirectly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        let sender = RecordingEmailSender()
        let delivery = TaskEmailDelivery(sender: sender, store: store)

        // 1. Slack-origin card with an explicit Email draft (Studio19 pattern)
        var slackOriginEmail = TaskInput(title: "Studio19: Tell Marco Copilot tracking is fixed")
        slackOriginEmail.origin = .slack
        slackOriginEmail.proposedAction = """
        To: Marco Rossi <m.rossi@studio19.example>
        Subject: Re: Your Acme Analytics trial for Studio19
        Ciao Marco,
        Quick update: Copilot tracking is now working for Studio19.
        Thanks,
        Alex
        """
        let studio = try store.add(slackOriginEmail)
        let parsedDraft = try XCTUnwrap(studio.todo.structuredAction?.email)
        let prepared1 = try await sender.prepare(parsedDraft)
        let receipt1 = try await delivery.send(prepared1, reviewed: studio.todo, revision: studio.revision)
        XCTAssertEqual(receipt1.to, ["m.rossi@studio19.example"])
        XCTAssertEqual(sender.sends, 1)

        // 2. Non-email card with an ad-hoc saved email draft (e.g. inline card-chat email card)
        var nonEmailTask = TaskInput(title: "Internal check")
        nonEmailTask.origin = .brainAgent
        nonEmailTask.proposedAction = "Action: Review the numbers and follow up."
        let added = try store.add(nonEmailTask)
        XCTAssertNil(added.todo.structuredAction?.email)
        let adHocDraft = EmailDraft(to: "marco@example.com", subject: "Quick follow-up", body: "Hi Marco,\n\nAll fixed.")
        try store.saveEmailDraft(item: added.todo, replacing: nil, with: EmailDraftState(draft: adHocDraft))
        let refreshed = try XCTUnwrap(store.list().first(where: { $0.id == added.id }))
        XCTAssertEqual(refreshed.todo.emailDraftState?.draft, adHocDraft)
        let prepared2 = try await sender.prepare(adHocDraft)
        let receipt2 = try await delivery.send(prepared2, reviewed: refreshed.todo, revision: refreshed.revision)
        XCTAssertEqual(receipt2.to, ["marco@example.com"])
        XCTAssertEqual(sender.sends, 2)
    }

    func testStatusOnlyNotesNeverFallBackToEmailDraftAndMultilingualGreetingsParse() throws {
        // Status-only follow-up notes on linked Gmail cards must NEVER become an EmailDraft
        XCTAssertNil(EmailDraft.parse(
            "No nudge due yet. You replied on 1 December, proposing Thursday, 3 December, at 10 am. Check on Wednesday afternoon; if not, a one line nudge in the same thread.",
            linked: true
        ))
        XCTAssertNil(EmailDraft.parse(
            "Wait for Sam until Tue 1 Dec, about 13:00 UTC.",
            linked: true
        ))
        XCTAssertNil(EmailDraft.parse(
            "Hold until 24 Nov, then check the thread.",
            linked: true
        ))

        // Real drafts with a timing note above explicit headers parse cleanly in pt-PT / IT / PT-BR
        let ptDraft = try XCTUnwrap(EmailDraft.parse("""
            Action: No nudge due yet. If Taylor hasn't booked by Wednesday afternoon, send below.
            To: Taylor Silva <taylor@consulting.example>
            Subject: Re: Updates in Acme Analytics: Perception & Sentiment

            Olá Ana,

            Só para confirmar se conseguiram encontrar um horário na quinta-feira.

            Um abraço,
            Alex
            """, linked: true))
        XCTAssertEqual(ptDraft.to, "taylor@consulting.example")
        XCTAssertTrue(ptDraft.body.hasPrefix("Olá Ana,"))
        XCTAssertFalse(ptDraft.body.contains("No nudge due yet"))

        XCTAssertNotNil(EmailDraft.parse("Ciao Marco,\n\nTutto ok!", linked: true))
        XCTAssertNotNil(EmailDraft.parse("Oi Mateo,\n\nTudo certo?", linked: true))
    }

    func testChannelEmailProseHeaderNeverHijacksToSlack() throws {
        let mayaText = """
            Agent's take:
            • Channel: email. Same thread as the 25 Nov send from alex@example.com, subject 'Re: Quick question about Harbor Media'.
            • Slack and brain search found nothing on her.
            Action: Approve to run these (each has an approval card):
            Step 1 [approve_agent_plan]: Create Maya's 2-week card-less trial.
            Step 2 [send_email]: Send email reply below to Maya Chen <maya.video@example.com>.
            To: Maya Chen <maya.video@example.com>
            Subject: Re: Quick question about Harbor Media

            Hey Maya,

            Your 2-week test account is live.

            Thanks,
            Alex
            """
        let parsed = try XCTUnwrap(ProposedAction.parse(mayaText))
        XCTAssertNil(parsed.slack)
        let email = try XCTUnwrap(parsed.email)
        XCTAssertEqual(email.to, "maya.video@example.com")
        XCTAssertEqual(email.subject, "Re: Quick question about Harbor Media")
        XCTAssertTrue(email.body.hasPrefix("Hey Maya,"))
        XCTAssertEqual(parsed.take.count, 2)

        // Unbulleted "Channel: email. Same thread..." must also never trigger SlackDraft.destinationHeader
        XCTAssertNil(SlackDraft.destinationHeader("Channel: email. Same thread as 25 Nov."))
        XCTAssertNil(SlackDraft.destinationHeader("Channel: Gmail"))
        XCTAssertEqual(SlackDraft.destinationHeader("Channel: #acme-clients"), "#acme-clients")
    }

    func testEmailClipboardTextCopiesBodyOnlyWithoutHeaders() {
        let draft = EmailDraft(
            to: "Tyler Brooks <tyler@wellnessco.example>",
            subject: "Re: WellnessCo Community Plan",
            body: "Hey Tyler,\n\nHere is the updated plan.\n\nThanks,\nAlex",
            cc: "team@wellnessco.example",
            bcc: "archive@example.com",
            from: "alex@example.com"
        )
        XCTAssertEqual(draft.clipboardText, "Hey Tyler,\n\nHere is the updated plan.\n\nThanks,\nAlex")
        XCTAssertFalse(draft.clipboardText.contains("From:"))
        XCTAssertFalse(draft.clipboardText.contains("To:"))
        XCTAssertFalse(draft.clipboardText.contains("Cc:"))
        XCTAssertFalse(draft.clipboardText.contains("Bcc:"))
        XCTAssertFalse(draft.clipboardText.contains("Subject:"))

        // Even if headers accidentally appear at the top of a body string, stripLeadingHeaders removes them
        let dirty = EmailDraft(
            to: "tyler@wellnessco.example",
            subject: "Re: WellnessCo Community Plan",
            body: "From: alex@example.com\nTo: Tyler Brooks <tyler@wellnessco.example>\nSubject: Re: WellnessCo Community Plan\n\nHey Tyler,\n\nBody only.",
            from: "alex@example.com"
        )
        XCTAssertEqual(dirty.clipboardText, "Hey Tyler,\n\nBody only.")
    }

    @MainActor
    private final class RecordingEmailSender: MessageSender {
        var sends = 0

        func prepare(_ draft: EmailDraft) async throws -> PreparedEmail {
            PreparedEmail(message: try GmailMessage(draft: draft, from: draft.from), reply: nil)
        }

        func send(_ prepared: PreparedEmail) async throws -> String {
            sends += 1
            return "fixture-message"
        }
    }

}
