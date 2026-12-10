import CryptoKit
import Foundation
import Network
import Security

struct GmailDesktopClient: Decodable {
    let client_id: String
    let client_secret: String

    static func load(path: String?) throws -> Self {
        var candidates: [String] = []
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append((path as NSString).expandingTildeInPath)
        }
        #if os(macOS)
        candidates.append(BrainConfig.current.brainHome.appendingPathComponent("secrets/gmail_client_secret.json").path)
        #endif
        candidates.append(("~/.taskboard/secrets/gmail_client_secret.json" as NSString).expandingTildeInPath)
        candidates.append(("~/.config/gws/client_secret.json" as NSString).expandingTildeInPath)

        for candidate in candidates {
            let url = URL(fileURLWithPath: candidate)
            if let data = try? Data(contentsOf: url),
               let client = try? JSONDecoder().decode(File.self, from: data).installed,
               !client.client_id.isEmpty, !client.client_secret.isEmpty {
                return client
            }
        }
        throw GmailSendingError.clientFile
    }

    private struct File: Decodable { let installed: GmailDesktopClient }
}

struct GmailAuthorization {
    static let scopes: Set<String> = ["https://www.googleapis.com/auth/gmail.send",
                                     "https://www.googleapis.com/auth/gmail.readonly"]
    let verifier: String
    let state: String
    let redirect: String

    static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw GmailSendingError.unavailable
        }
        return Data(bytes).gmailBase64URL
    }

    func consentURL(clientID: String) -> URL {
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).gmailBase64URL
        var items: [URLQueryItem] = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scopes.sorted().joined(separator: " ")),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state), .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent")
        ]
        if let hint = GmailIdentity.connectedAccount, !hint.isEmpty {
            items.append(.init(name: "login_hint", value: hint))
        }
        url.queryItems = items
        return url.url!
    }

    func callback(_ target: String) -> Result<String, GmailSendingError>? {
        Self.callback(target, state: state)
    }

    static func callback(_ target: String, state: String) -> Result<String, GmailSendingError>? {
        guard target.hasPrefix("/?"), let items = URLComponents(string: target)?.queryItems else { return nil }
        let states = items.filter { $0.name == "state" }
        guard states.count == 1, states.first?.value == state else { return nil }
        if items.contains(where: { $0.name == "error" }) { return .failure(.consent) }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else { return nil }
        return .success(code)
    }

    func exchangeParameters(code: String) -> [URLQueryItem] {
        [.init(name: "grant_type", value: "authorization_code"), .init(name: "code", value: code),
         .init(name: "redirect_uri", value: redirect), .init(name: "code_verifier", value: verifier)]
    }
}

final class GmailLoopback {
    private let queue = DispatchQueue(label: "dev.taskboard.gmail.loopback")
    private let listener: NWListener
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    let events: AsyncThrowingStream<String, Error>
    private let state: String
    private var sockets: [ObjectIdentifier: NWConnection] = [:]
    private var handled = false

    init(state: String) throws {
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        do { listener = try NWListener(using: parameters) }
        catch { throw GmailSendingError.callback }
        (events, continuation) = AsyncThrowingStream.makeStream()
        listener.stateUpdateHandler = { [weak self] update in self?.listenerChanged(update) }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 180) { [weak self] in
            self?.continuation.finish(throwing: GmailSendingError.callback)
        }
    }

    func stop() {
        queue.async { [self] in
            listener.cancel()
            for socket in sockets.values { socket.cancel() }
            sockets.removeAll()
            continuation.finish()
        }
    }

    private func listenerChanged(_ update: NWListener.State) {
        switch update {
        case .ready:
            if let port = listener.port, port.rawValue != 0 { continuation.yield("http://127.0.0.1:\(port.rawValue)") }
            else { continuation.finish(throwing: GmailSendingError.callback) }
        case .failed, .cancelled:
            continuation.finish(throwing: GmailSendingError.callback)
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !handled, sockets.count < 8 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        sockets[id] = connection
        connection.start(queue: queue)
        read(connection, received: Data())
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard let connection else { return }
            self?.close(connection)
        }
    }

    private func read(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak connection] data, _, done, error in
            guard let self, let connection, self.sockets[ObjectIdentifier(connection)] != nil else { return }
            let buffer = received + (data ?? Data())
            if buffer.count <= 8192, let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, request: String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil || buffer.count >= 8192 {
                self.close(connection)
            } else {
                self.read(connection, received: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let line = request.components(separatedBy: "\r\n")[0].split(separator: " ")
        var result: Result<String, GmailSendingError>?
        if !handled, line.count == 3, line[0] == "GET", line[2].hasPrefix("HTTP/1.") {
            result = GmailAuthorization.callback(String(line[1]), state: state)
        }
        if result != nil { handled = true }
        let status = result == nil ? "400 Bad Request" : "200 OK"
        let body = result == nil ? "Invalid sign-in callback." : "Return to Task OS to finish connecting Gmail. You can close this tab."
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            self.close(connection)
            switch result {
            case let .success(code): self.continuation.yield(code)
            case let .failure(error): self.continuation.finish(throwing: error)
            case nil: break
            }
        })
    }

    private func close(_ connection: NWConnection) {
        sockets.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }
}
