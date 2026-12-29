import Foundation
import Network

/// Just enough of Parsec's web API to sign in to a pretend account.
public final class FakeAPI: @unchecked Sendable {
    public static let password = "demo"
    public static let twoFactorCode = "123456"

    private let queue = DispatchQueue(label: "fakepc.api")
    private let listener: NWListener

    public init(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
    }

    public func start() {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            receive(connection, Data())
        }
        listener.start(queue: queue)
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return connection.cancel() }
            let buffer = buffer + (data ?? Data())
            guard let request = Request(buffer) else {
                return isComplete ? connection.cancel() : receive(connection, buffer)
            }
            let (status, body) = respond(to: request)
            let head = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private struct Request {
        let line: String
        let headers: String
        let body: Data

        init?(_ data: Data) {
            guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            headers = String(decoding: data[..<end.lowerBound], as: UTF8.self)
            line = headers.components(separatedBy: "\r\n")[0]
            let length = headers.lowercased().components(separatedBy: "content-length: ").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            body = data[end.upperBound...]
            if body.count < length { return nil }
        }
    }

    private func respond(to request: Request) -> (Int, String) {
        if request.line.hasPrefix("POST /v1/auth") {
            let fields = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String] ?? [:]
            guard fields["password"] == Self.password else { return (403, #"{"error":"Your email or password is incorrect.","codes":[]}"#) }
            if fields["email"]?.contains("2fa") == true, fields["tfa"] != Self.twoFactorCode {
                return (403, #"{"error":"Your two-factor code is incorrect.","tfa_required":true,"codes":[]}"#)
            }
            return (201, #"{"session_id":"fake-session"}"#)
        }
        guard request.headers.contains("Bearer fake-session") else { return (401, #"{"codes":[{"type":"session_incorrect"}],"error":"bad session"}"#) }
        if request.line.hasPrefix("GET /v2/hosts") {
            return (200, #"{"data":[{"peer_id":"fake-1","name":"Workshop","user":{"id":1,"name":"demo"},"players":0},{"peer_id":"fake-2","name":"Living Room","user":{"id":1,"name":"demo"},"players":1},{"peer_id":"fake-3","name":"Render Box","user":{"id":2,"name":"Noor"},"players":0,"online":false}],"has_more":false}"#)
        }
        if request.line.hasPrefix("GET /me") { return (200, #"{"data":{"id":1,"name":"demo"}}"#) }
        return (404, "{}")
    }
}
