import Foundation

package struct TaskIngestionAPI: Sendable {
    package static let port: UInt16 = 47831
    package static let address = "127.0.0.1"
    package static let host = "\(address):\(port)"
    package static let maxBody = 32 * 1024

    package struct Response {
        package let status: Int
        package let body: Data

        package init(status: Int, body: Data = Data(#"{"error":"Request failed"}"#.utf8)) {
            self.status = status
            self.body = body
        }
    }

    private let store: TaskStore
    private let token: [UInt8]

    package init(store: TaskStore, token: String) {
        self.store = store
        self.token = Array("Bearer \(token)".utf8)
    }

    package func respond(method: String, path: String, headers: [String: String], body: Data,
                         expectedHost: String = Self.host) -> Response {
        guard headers["host"] == expectedHost, body.count <= Self.maxBody else { return Response(status: 400) }
        let authorization = Array((headers["authorization"] ?? "").utf8)
        guard authorization.count == token.count,
              zip(authorization, token).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else {
            return Response(status: 401)
        }
        guard let url = URLComponents(string: path), path.hasPrefix("/"), url.host == nil,
              url.fragment == nil, url.percentEncodedPath == url.path else { return Response(status: 400) }
        do {
            let key = headers["idempotency-key"]
            let decoder = JSONDecoder()
            switch (method, url.path) {
            case ("POST", "/v1/tasks"):
                guard url.query == nil else { throw TaskStoreError.invalid }
                let record = try store.add(decoder.decode(TaskInput.self, from: body), key: key)
                return Response(status: 201, body: try TaskCommand.json(record))
            case ("GET", "/v1/tasks"):
                guard body.isEmpty else { throw TaskStoreError.invalid }
                let query = url.queryItems ?? []
                var status: TodoStatus?
                if !query.isEmpty {
                    guard query.count == 1, query[0].name == "status", let raw = query[0].value,
                          let value = TodoStatus(rawValue: raw) else { throw TaskStoreError.invalid }
                    status = value
                }
                return Response(status: 200, body: try TaskCommand.json(store.list(status: status)))
            case ("PATCH", let path) where path.hasPrefix("/v1/tasks/"):
                guard url.query == nil else { throw TaskStoreError.invalid }
                let id = String(path.dropFirst("/v1/tasks/".count))
                let record = try store.patch(id: id, decoder.decode(TaskPatch.self, from: body), key: key)
                return Response(status: 200, body: try TaskCommand.json(record))
            case ("POST", "/v1/session-events"):
                guard url.query == nil else { throw TaskStoreError.invalid }
                let record = try store.ingest(decoder.decode(TaskSessionEvent.self, from: body))
                return Response(status: 200, body: try TaskCommand.json(record))
            default: return Response(status: 404)
            }
        } catch is DecodingError {
            return Response(status: 400)
        } catch TaskStoreError.invalid {
            return Response(status: 400)
        } catch TaskStoreError.missing {
            return Response(status: 404)
        } catch TaskStoreError.conflict {
            return Response(status: 409)
        } catch {
            return Response(status: 503)
        }
    }
}
