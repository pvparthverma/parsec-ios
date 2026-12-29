import Foundation
import Testing
@testable import StreamKit

struct ControlMessageTests {
    @Test func matchesTheWireFormat() {
        #expect(Array(ControlMessage.move(toX: 258, y: -1).encoded()) == [0, 0, 0, 0, 0, 0, 1, 2, 255, 255, 255, 255, 3])
        #expect(Array(ControlMessage.key(40, down: true).encoded()) == [0, 0, 0, 40, 0, 0, 0, 0, 0, 0, 0, 1, 0])
        #expect(Array(ControlMessage.gamepad(1, axis: .rightTrigger, value: 32767).encoded()) == [0, 0, 0, 5, 0, 0, 127, 255, 0, 0, 0, 1, 5])
    }

    @Test func roundTrips() throws {
        let message = ControlMessage.text(.userData, id: 11, "{\"é\":1}")
        let decoded = try #require(ControlMessage(decoding: message.encoded()))
        #expect(decoded == message)
        #expect(decoded.textBody == Data("{\"é\":1}".utf8))
        #expect(ControlMessage(decoding: Data([1, 2, 3])) == nil)
    }

    @Test func rejectsATextLengthBeyondTheBody() {
        #expect(ControlMessage(.userData, 500, 11, 0, body: Data([1, 2])).textBody == nil)
        #expect(ControlMessage(.userData, -1, 11, 0, body: Data([1, 2])).textBody == nil)
    }

    @Test func readsCursors() throws {
        func record(size: Int32, flags: UInt16, image: [UInt8]) -> ControlMessage {
            var body = Data(repeating: 0, count: 3)
            withUnsafeBytes(of: size.bigEndian) { body.append(contentsOf: $0) }
            for value in [32, 24, 700, 400, 5, 6, flags] as [UInt16] {
                withUnsafeBytes(of: value.bigEndian) { body.append(contentsOf: $0) }
            }
            return ControlMessage(.cursor, body: body + image)
        }
        let cursor = try #require(CursorUpdate(record(size: 3, flags: 0x100, image: [9, 8, 7])))
        #expect((cursor.width, cursor.height, cursor.x, cursor.y, cursor.hotX, cursor.hotY) == (32, 24, 700, 400, 5, 6))
        #expect(cursor.isRelative && !cursor.isHidden)
        #expect(cursor.image == Data([9, 8, 7]))
        #expect(CursorUpdate(record(size: 0, flags: 0x200, image: []))?.isHidden == true)
        #expect(CursorUpdate(record(size: 99, flags: 0, image: [1])) == nil)
        #expect(CursorUpdate(ControlMessage(.cursor)) == nil)
    }
}

struct SDPTests {
    @Test func parsesCandidates() throws {
        let host = try #require(SDP.candidate("candidate:842 1 udp 2122 192.168.1.9 5123 typ host generation 0"))
        #expect(host == PeerCandidate(ip: "192.168.1.9", port: 5123, lan: true, fromStun: false, sync: false))
        #expect(SDP.candidate("candidate:842 1 udp 1 1.2.3.4 99 typ srflx raddr 0.0.0.0 rport 0")?.fromStun == true)
        #expect(SDP.candidate("candidate:842 1 tcp 1 192.168.1.9 9 typ host tcptype active") == nil)
        #expect(SDP.candidate("candidate:842 1 udp 1 abc.local 9 typ host") == nil)
    }

    @Test func refusesCredentialsThatCouldInjectSDP() {
        #expect(!PeerCredentials(iceUfrag: "a\r\na=evil", icePwd: "b", fingerprint: "c").isWellFormed)
        #expect(!PeerCredentials(iceUfrag: "", icePwd: "b", fingerprint: "c").isWellFormed)
        #expect(PeerCredentials(iceUfrag: "ab+/", icePwd: "b", fingerprint: "sha-256 AA:BB").isWellFormed)
    }
}

/// Answers requests from a table, so no test touches Parsec's servers.
private final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
        }
        let (status, text) = Self.handler!(request, body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct ParsecAPITests {
    private func api(_ handler: @escaping (URLRequest, Data) -> (Int, String)) -> ParsecAPI {
        StubProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return ParsecAPI(baseURL: URL(string: "https://api.test")!, session: URLSession(configuration: configuration))
    }

    @Test func signsIn() async throws {
        let api = api { request, body in
            let json = try! JSONSerialization.jsonObject(with: body) as! [String: String]
            #expect(request.httpMethod == "POST" && request.url?.path == "/v1/auth")
            #expect(json == ["email": "me@example.com", "password": " keep spaces ", "tfa": "123456"])
            return (201, #"{"session_id":"abc","user_id":1}"#)
        }
        #expect(try await api.signIn(email: " me@example.com ", password: " keep spaces ", code: "123 456") == "abc")
    }

    @Test func acceptsTheOlderSignInResponse() async throws {
        let api = api { _, _ in (200, #"{"data":{"id":"old"}}"#) }
        #expect(try await api.signIn(email: "a", password: "b") == "old")
    }

    @Test func asksForATwoFactorCodeOnlyOnce() async {
        let api = api { _, _ in (403, #"{"error":"Two-factor code required","tfa_required":true}"#) }
        await #expect(throws: APIError.needsTwoFactorCode) { try await api.signIn(email: "a", password: "b") }
        await #expect(throws: APIError.rejected("Two-factor code required")) { try await api.signIn(email: "a", password: "b", code: "1") }
    }

    @Test func passesOnRejections() async {
        // The real reply to an empty sign-in.
        let api = api { _, _ in (403, #"{"error":"Must supply email.","codes":[]}"#) }
        await #expect(throws: APIError.rejected("Must supply email.")) { try await api.signIn(email: "", password: "") }
    }

    @Test func listsComputers() async throws {
        let api = api { request, _ in
            #expect(request.url?.absoluteString == "https://api.test/v2/hosts?mode=desktop&public=false")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            return (200, #"{"data":[{"peer_id":"p1","name":"DESK","user":{"id":7,"name":"Sam","warp":false},"players":1,"self":false},{"peer_id":"p2","name":" ","online":false}],"has_more":false}"#)
        }
        let computers = try await api.computers(token: "tok")
        #expect(computers.map(\.name) == ["DESK", "Unnamed PC"])
        #expect(computers.map(\.isOnline) == [true, false])
        #expect(computers[0].owner?.name == "Sam" && computers[0].guestCount == 1)
    }

    @Test func noticesAnExpiredSession() async {
        // The real reply to a request with a bad session.
        let api = api { _, _ in (401, #"{"codes":[{"type":"session_incorrect"}],"error":"no session ID in request header"}"#) }
        await #expect(throws: APIError.sessionExpired) { try await api.computers(token: "x") }
    }
}
