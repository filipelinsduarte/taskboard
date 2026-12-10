import CSQLite
import Foundation
import XCTest
@testable import Shared

final class GmailSendingTests: XCTestCase {
    func testRecipientFormsAndMIME() throws {
        let draft = try XCTUnwrap(EmailDraft.parse("""
            To: "Santos, João" <joao@example.com>, Ana ana@example.com
            Cc: Luís <luis@example.com>
            Subject: Re: Reunião

            Olá, João!
            Até já.
            """))
        let mail = try GmailMessage(draft: draft, from: GmailIdentity.preferredFrom)
        XCTAssertEqual(mail.to, ["joao@example.com", "ana@example.com"])
        XCTAssertEqual(mail.cc, ["luis@example.com"])
        let reply = GmailReply(threadID: "thread", messageID: "<parent@example.com>", subject: "Reunião",
                               references: ["<root@example.com>"])
        let mime = mail.mime(reply: reply, at: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(mime.contains("From: \(mail.fromHeader)\r\n"))
        XCTAssertTrue(mail.fromHeader.contains(GmailIdentity.preferredFrom))
        XCTAssertTrue(mime.contains("To: joao@example.com, ana@example.com\r\n"))
        XCTAssertTrue(mime.contains("Cc: luis@example.com\r\n"))
        XCTAssertTrue(mime.contains("Subject: =?UTF-8?B?UmU6IFJldW5pw6Nv?=\r\n"))
        XCTAssertTrue(mime.contains("In-Reply-To: <parent@example.com>\r\n"))
        XCTAssertTrue(mime.contains("References: <root@example.com> <parent@example.com>\r\n"))
        let payload = try XCTUnwrap(mime.components(separatedBy: "\r\n\r\n").last)
        let body = try XCTUnwrap(Data(base64Encoded: payload, options: .ignoreUnknownCharacters))
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "Olá, João!\r\n\r\nAté já.")
        XCTAssertThrowsError(try GmailMessage(draft: .init(to: "sam@example.com\r\nBcc: away@example.com",
                                                           subject: "Hello", body: "Hi"), from: GmailIdentity.preferredFrom))
        let broken = try XCTUnwrap(EmailDraft.parse("To: sam@example.com, invalid\nSubject: Hello\n\nHi"))
        XCTAssertThrowsError(try GmailMessage(draft: broken, from: GmailIdentity.preferredFrom))
    }

    func testFromSelectionSupportsPrimaryAndVerifiedAliases() {
        let primary = GmailAlias(sendAsEmail: "owner@gmail.com", isPrimary: true, verificationStatus: nil)
        let other = GmailAlias(sendAsEmail: "another@example.com", isPrimary: false, verificationStatus: "accepted")
        let pending = GmailAlias(sendAsEmail: "unverified@example.com", isPrimary: false, verificationStatus: "pending")
        XCTAssertEqual(GmailIdentity.choices([primary, other, pending]), ["owner@gmail.com", "another@example.com"])
        XCTAssertEqual(GmailIdentity.from(aliases: [pending], selected: nil), nil)
        XCTAssertEqual(GmailIdentity.from(aliases: [primary, other, pending], selected: nil), primary.sendAsEmail)
        XCTAssertEqual(GmailIdentity.from(aliases: [primary, other, pending], selected: other.sendAsEmail), other.sendAsEmail)
        XCTAssertEqual(GmailIdentity.from(aliases: [primary, other, pending], selected: pending.sendAsEmail), primary.sendAsEmail)
    }

    func testOAuthPKCEAndCallbackState() throws {
        let flow = GmailAuthorization(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
                                      state: "test-state", redirect: "http://127.0.0.1:12345")
        let url = flow.consentURL(clientID: "fixture-client")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertTrue(query.contains(.init(name: "code_challenge", value: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")))
        XCTAssertTrue(query.contains(.init(name: "code_challenge_method", value: "S256")))
        XCTAssertEqual(Set(query.first { $0.name == "scope" }?.value?.split(separator: " ").map(String.init) ?? []),
                       ["https://www.googleapis.com/auth/gmail.send", "https://www.googleapis.com/auth/gmail.readonly"])
        XCTAssertNil(flow.callback("/?code=fixture&state=wrong"))
        XCTAssertNil(flow.callback("/?code=fixture&state=test-state&state=test-state"))
        XCTAssertEqual(try flow.callback("/?code=fixture%2Bcode&state=test-state")?.get(), "fixture+code")
        XCTAssertThrowsError(try flow.callback("/?error=access_denied&state=test-state")?.get())
    }

    func testLoopbackAcceptsOnlyStateMatchedCode() async throws {
        let loopback = try GmailLoopback(state: "expected-state")
        defer { loopback.stop() }
        var events = loopback.events.makeAsyncIterator()
        let event = try await events.next()
        let redirect = try XCTUnwrap(event)
        let endpoint = try XCTUnwrap(URL(string: redirect))
        XCTAssertEqual(endpoint.host, "127.0.0.1")
        XCTAssertGreaterThan(endpoint.port ?? 0, 0)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: config)
        let invalid = try XCTUnwrap(URL(string: redirect + "/?code=discard&state=wrong"))
        let valid = try XCTUnwrap(URL(string: redirect + "/?code=fixture&state=expected-state"))
        let (_, rejection) = try await session.data(from: invalid)
        XCTAssertEqual((rejection as? HTTPURLResponse)?.statusCode, 400)
        let (_, accepted) = try await session.data(from: valid)
        XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 200)
        let code = try await events.next()
        XCTAssertEqual(code, "fixture")
    }

    func testMockOAuthExchangeEscapesCodeAndRefreshFields() async throws {
        var requests = 0
        let api = GmailAPI(transport: { request in
            requests += 1
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "oauth2.googleapis.com")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            XCTAssertTrue(body.contains("client_secret=fixture%2Bvalue"))
            if requests == 1 {
                XCTAssertTrue(body.contains("grant_type=authorization_code"))
                XCTAssertTrue(body.contains("code=fixture%2Bcode"))
                XCTAssertTrue(body.contains("code_verifier=verifier"))
            } else {
                XCTAssertTrue(body.contains("grant_type=refresh_token"))
                XCTAssertTrue(body.contains("refresh_token=sample%2Brefresh"))
            }
            let payload = requests == 1
                ? #"{"access_token":"sample-access","refresh_token":"sample+refresh","expires_in":3600}"#
                : #"{"access_token":"refreshed-access","expires_in":3600}"#
            return (Data(payload.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let client = GmailDesktopClient(client_id: "fixture-id", client_secret: "fixture+value")
        let flow = GmailAuthorization(verifier: "verifier", state: "state", redirect: "http://127.0.0.1:12345")
        let first = try await api.exchange(client: client, parameters: flow.exchangeParameters(code: "fixture+code"))
        let second = try await api.exchange(client: client, parameters: [
            .init(name: "grant_type", value: "refresh_token"), .init(name: "refresh_token", value: first.refresh_token)
        ])
        XCTAssertEqual(second.access_token, "refreshed-access")
        XCTAssertEqual(requests, 2)
    }

    func testDeliveryTimeoutMakesOneRequestAndLeavesOutcomeUnknown() async throws {
        var requests = 0
        let api = GmailAPI(transport: { request in
            requests += 1
            XCTAssertEqual(request.httpMethod, "POST")
            throw URLError(.timedOut)
        })
        let mail = try GmailMessage(draft: .init(to: "sam@example.com", subject: "Hello", body: "Hi"),
                                    from: GmailIdentity.preferredFrom)
        let reply = try await api.reply(to: mail, token: "fixture")
        XCTAssertNil(reply)
        XCTAssertEqual(requests, 0)
        do {
            _ = try await api.send(mail, reply: nil, token: "fixture")
            XCTFail("Expected unknown delivery outcome")
        } catch GmailSendingError.deliveryUnknown {}
        XCTAssertEqual(requests, 1)
    }

    func testMockNetworkChoosesLatestExactMatchAndSendsConfirmedThread() async throws {
        var didSend = false
        let api = GmailAPI(transport: { request in
            let url = try XCTUnwrap(request.url)
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let data: String
            switch url.lastPathComponent {
            case "messages":
                let q = try XCTUnwrap(parameters.first { $0.name == "q" }?.value)
                XCTAssertTrue(q.contains("subject:\"Reunião\" newer_than:60d"))
                XCTAssertTrue(q.contains("from:joao@example.com to:joao@example.com"))
                data = #"{"messages":[{"id":"similar"},{"id":"older"},{"id":"newer"}]}"#
            case "send":
                didSend = true
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
                XCTAssertEqual(payload["threadId"], "right")
                let raw = try XCTUnwrap(payload["raw"])
                XCTAssertNil(raw.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
                data = #"{"id":"sent-fixture"}"#
            default:
                let id = url.lastPathComponent
                let time = ["similar": 300, "newer": 200, "older": 100][id] ?? 0
                let subject = ["similar": "Reunião amanhã", "newer": "=?UTF-8?Q?Reuni=C3=A3o?="][id] ?? "Reunião"
                let thread = id == "newer" ? "right" : "other"
                data = """
                    {"threadId":"\(thread)","internalDate":"\(time)","payload":{"headers":[
                        {"name":"Message-ID","value":"<\(id)@example.com>"},
                        {"name":"Subject","value":"\(subject)"},
                        {"name":"From","value":"João <joao@example.com>"}
                    ]}}
                    """
            }
            return (Data(data.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let draft = EmailDraft(to: "joao@example.com", subject: "Re: Reunião", body: "Olá")
        let mail = try GmailMessage(draft: draft, from: GmailIdentity.preferredFrom)
        let reply = try await api.reply(to: mail, token: "fixture")
        XCTAssertEqual(reply?.threadID, "right")
        XCTAssertEqual(reply?.messageID, "<newer@example.com>")
        XCTAssertFalse(didSend)
        let id = try await api.send(mail, reply: reply, token: "fixture")
        XCTAssertEqual(id, "sent-fixture")
        XCTAssertTrue(didSend)
    }

    func testSendReservationAcrossConnectionsAndNotionReceipt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.sqlite3")
        let store = try TaskStore(url: url)
        let second = try TaskStore(url: url)
        let page = UUID().uuidString
        var input = TaskInput(title: "João")
        input.proposedAction = "To: joao@example.com\nSubject: Update\n\nHi"
        try store.reconcileNotion(.init(id: page, url: nil, version: "2026-06-01T09:00:00Z", status: "To do",
                                       importID: nil, input: input), source: "fixture")
        let task = try XCTUnwrap(store.list().first)
        let now = try XCTUnwrap(Formatting.dueDate("2026-06-01T12:30:00Z"))
        let lease = try store.reserveEmail(taskID: task.id, revision: task.revision, body: "Hi", at: now)
        XCTAssertThrowsError(try second.reserveEmail(taskID: task.id, revision: task.revision, body: "Hi", at: now))
        XCTAssertThrowsError(try second.reserveEmail(taskID: task.id, revision: task.revision, body: "Edited", at: now))
        try store.recordEmail(lease, messageID: "gmail-fixture", to: ["joao@example.com"], at: now)
        let result = try XCTUnwrap(second.list().first)
        XCTAssertEqual(result.gmailMessageID, "gmail-fixture")
        XCTAssertEqual(result.sentAt.flatMap(Formatting.dueDate), now)
        XCTAssertEqual(result.input.status, .waiting)
        XCTAssertEqual(try second.notionIntent()?.remoteStatus, "Waiting on others")
        XCTAssertEqual(try second.notionApproval()?.text,
                       "Sent from Task OS 2026-06-01T12:30:00Z: email to joao@example.com, Gmail message id gmail-fixture")
        XCTAssertThrowsError(try second.reserveEmail(taskID: task.id, revision: result.revision, body: "Hi",
                                                     at: now.addingTimeInterval(599)))
        let next = try second.reserveEmail(taskID: task.id, revision: result.revision, body: "Hi",
                                           at: now.addingTimeInterval(600))
        try second.releaseEmail(next)
        XCTAssertNoThrow(try store.reserveEmail(taskID: task.id, revision: result.revision, body: "Hi",
                                                at: now.addingTimeInterval(600)))
    }

    func testDraftRevisionGetsItsOwnReceiptAndPendingSendBlocksDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(url: root.appendingPathComponent("tasks.sqlite3"))
        var input = TaskInput(title: "Sam")
        input.proposedAction = "To: sam@example.com\nSubject: Update\n\nHello"
        let task = try store.add(input)
        let lease = try store.reserveEmail(taskID: task.id, revision: task.revision, body: "Hello")
        XCTAssertThrowsError(try store.delete(id: task.id, revision: task.revision))
        try store.recordEmail(lease, messageID: "first-email", to: ["sam@example.com"])
        let sent = try XCTUnwrap(store.list().first)
        XCTAssertThrowsError(try store.reserveEmail(taskID: task.id, revision: sent.revision, body: "Hello"))
        var patch = TaskPatch(revision: sent.revision)
        patch.title = "Sam’s follow-up"
        let updated = try store.patch(id: task.id, patch)
        let next = try store.reserveEmail(taskID: task.id, revision: updated.revision, body: "Hello")
        try store.releaseEmail(next)
        try store.delete(id: task.id, revision: updated.revision)
    }

    func testVersionFourMigrationPreservesOutboxAndTerminalStatuses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = root.appendingPathComponent("tasks.sqlite3")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let fixture = """
            PRAGMA user_version = 4;
            CREATE TABLE store_state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            INSERT INTO store_state VALUES ('revision', '4');
            CREATE TABLE sessions(tool TEXT, session_id TEXT, context_task_id TEXT REFERENCES tasks(id), PRIMARY KEY(tool, session_id));
            CREATE TABLE tasks(
                id TEXT PRIMARY KEY, title TEXT, notes TEXT, proposed_action TEXT,
                status TEXT CHECK(status IN ('needs_me','waiting','scheduled','done','archived')),
                origin TEXT DEFAULT 'notion', kind TEXT DEFAULT 'task', client TEXT, person TEXT, due TEXT,
                priority TEXT, source_url TEXT, created_at TEXT DEFAULT '2026-06-01T00:00:00Z',
                updated_at TEXT DEFAULT '2026-06-01T00:00:00Z', completed_at TEXT, revision INTEGER DEFAULT 1,
                activation_revision INTEGER, approved_at TEXT, notion_page_id TEXT, notion_page_url TEXT,
                notion_data_source_id TEXT, import_id TEXT, remote_status TEXT, remote_version TEXT,
                dedupe_key TEXT, legacy_source TEXT, session_tool TEXT, session_id TEXT
            );
            CREATE TABLE notion_outbox(page_id TEXT PRIMARY KEY, task_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
                revision INTEGER, status TEXT, edited_at TEXT, remote_status TEXT, remote_version TEXT,
                attempted INTEGER, approval_at TEXT, comment_text TEXT);
            INSERT INTO tasks(id,title,status,remote_status) VALUES
                ('first','Approved','waiting','In progress'), ('second','External work','needs_me','In progress'),
                ('third','Done','done','In progress'), ('fourth','Archived','archived','In progress');
            INSERT INTO notion_outbox(page_id,task_id,revision,status,approval_at)
                VALUES ('page','first',1,'waiting','2026-06-01T00:00:00Z');
            INSERT INTO sessions VALUES ('codex','session','first');
            """
        XCTAssertEqual(sqlite3_exec(db, fixture, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let store = try TaskStore(url: url)
        XCTAssertEqual(try store.list().map { $0.input.status }, [.inProgress, .inProgress, .done, .archived])
        XCTAssertEqual(try store.notionIntent()?.status, .inProgress)
        XCTAssertEqual(NotionStatus.local("In progress"), .inProgress)
        XCTAssertEqual(NotionStatus.remote(.inProgress), "In progress")
    }
}
