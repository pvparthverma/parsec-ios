import Foundation

/// The part of a WebRTC description that Parsec exchanges instead of full SDP.
package struct PeerCredentials: Codable, Equatable {
    package var iceUfrag: String
    package var icePwd: String
    package var fingerprint: String

    package init(iceUfrag: String, icePwd: String, fingerprint: String) {
        self.iceUfrag = iceUfrag
        self.icePwd = icePwd
        self.fingerprint = fingerprint
    }

    enum CodingKeys: String, CodingKey {
        case iceUfrag = "ice_ufrag"
        case icePwd = "ice_pwd"
        case fingerprint
    }

    /// These strings are pasted into SDP, so a line break would let the other side add attributes.
    var isWellFormed: Bool {
        [iceUfrag, icePwd, fingerprint].allSatisfy { value in
            !value.isEmpty && value.count < 512 && value.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 }
        }
    }
}

package struct PeerCandidate: Codable, Equatable {
    package var ip: String
    package var port: Int
    var lan: Bool
    var fromStun: Bool
    /// Marks the end of candidates instead of carrying one.
    var sync: Bool

    static let endOfCandidates = PeerCandidate(ip: "1.2.3.4", port: 1234, lan: false, fromStun: false, sync: true)

    enum CodingKeys: String, CodingKey {
        case ip, port, lan, sync
        case fromStun = "from_stun"
    }

    init(ip: String, port: Int, lan: Bool, fromStun: Bool, sync: Bool) {
        self.ip = ip
        self.port = port
        self.lan = lan
        self.fromStun = fromStun
        self.sync = sync
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ip = try container.decodeIfPresent(String.self, forKey: .ip) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 0
        lan = container.flag(.lan)
        fromStun = container.flag(.fromStun)
        sync = container.flag(.sync)
    }
}

private extension KeyedDecodingContainer {
    /// Hosts send these as either booleans or 0 and 1.
    func flag(_ key: Key) -> Bool {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        return ((try? decode(Int.self, forKey: key)) ?? 0) != 0
    }
}

private struct OutgoingEnvelope<Payload: Encodable>: Encodable {
    let action: String
    let version = 1
    let payload: Payload
}

private struct IncomingEnvelope<Payload: Decodable>: Decodable {
    let payload: Payload
}

/// The WebSocket that introduces the two peers to each other.
final class Signaling: NSObject, URLSessionWebSocketDelegate {
    enum Event {
        case offerSent
        case answered(PeerCredentials)
        case candidate(PeerCandidate)
        case failed(StreamFailure)
    }

    let attemptID = UUID().uuidString.lowercased()

    private let url: URL
    private let token: String
    private let peerID: String
    private let queue: DispatchQueue
    private let onEvent: (Event) -> Void
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var offer: PeerCredentials?
    private var isClosed = false

    /// `onEvent` is called on `queue`, and every method must be too.
    init(url: URL, token: String, peerID: String, queue: DispatchQueue, onEvent: @escaping (Event) -> Void) {
        self.url = url
        self.token = token
        self.peerID = peerID
        self.queue = queue
        self.onEvent = onEvent
    }

    func connect(offering credentials: PeerCredentials) {
        offer = credentials
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: delegateQueue)
        // The session token travels as the WebSocket subprotocol, never in the URL.
        let socket = session.webSocketTask(with: url, protocols: [token])
        self.session = session
        self.socket = socket
        socket.resume()
        receive(from: socket)
    }

    func send(_ candidate: PeerCandidate) {
        struct Payload: Encodable {
            struct Body: Encodable {
                let ver_data = 1
                let versions = Self.versions
                let ip: String
                let port: Int
                let lan: Bool
                let from_stun: Bool
                let sync: Bool
                static let versions = Signaling.versions
            }
            let to: String
            let attempt_id: String
            let data: Body
        }
        send("candex", Payload(to: peerID, attempt_id: attemptID, data: .init(
            ip: candidate.ip, port: candidate.port, lan: candidate.lan, from_stun: candidate.fromStun, sync: candidate.sync)))
    }

    /// Withdraws an offer the host hasn't answered, so its approval prompt goes away.
    func cancelOffer() {
        struct Payload: Encodable {
            let to: String
            let attempt_id: String
        }
        send("offer_cancel", Payload(to: peerID, attempt_id: attemptID))
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        socket?.cancel(with: .normalClosure, reason: nil)
        session?.finishTasksAndInvalidate()
        socket = nil
        session = nil
    }

    // MARK: -

    private static let versions = ["p2p": 1, "bud": 1, "init": 1, "video": 1, "audio": 1, "control": 1]

    private func sendOffer() {
        struct Payload: Encodable {
            struct Body: Encodable {
                let ver_data = 1
                let creds: PeerCredentials
                let mode = 2
                let versions: [String: Int]
            }
            let to: String
            let attempt_id: String
            let secret = ""
            let data: Body
        }
        guard let offer else { return }
        send("offer", Payload(to: peerID, attempt_id: attemptID, data: .init(creds: offer, versions: Self.versions)))
        onEvent(.offerSent)
    }

    private func send<P: Encodable>(_ action: String, _ payload: P) {
        guard !isClosed, let socket,
              let data = try? JSONEncoder().encode(OutgoingEnvelope(action: action, payload: payload)) else { return }
        // A failed send also ends the receive loop, which reports it.
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func receive(from socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            queue.async {
                guard !self.isClosed else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text): self.handle(Data(text.utf8))
                    case .data(let data): self.handle(data)
                    @unknown default: break
                    }
                    self.receive(from: socket)
                case .failure:
                    let status = (socket.response as? HTTPURLResponse)?.statusCode
                    self.fail(status == 401 || status == 403 ? .sessionExpired : .signalingLost)
                }
            }
        }
    }

    private func handle(_ data: Data) {
        struct Header: Decodable {
            struct Payload: Decodable { let attempt_id: String? }
            let action: String
            let payload: Payload?
        }
        struct Answer: Decodable {
            struct Body: Decodable { let creds: PeerCredentials? }
            let approved: Bool?
            let data: Body?
        }
        struct Candidate: Decodable { let data: PeerCandidate }
        struct Close: Decodable { let reason: String? }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return }
        if let attempt = header.payload?.attempt_id, attempt != attemptID { return }

        switch header.action {
        case "answer_relay":
            guard let answer = try? decoder.decode(IncomingEnvelope<Answer>.self, from: data).payload else { return fail(.invalidResponse) }
            guard answer.approved == true else { return fail(.declined) }
            guard let credentials = answer.data?.creds, credentials.isWellFormed else { return fail(.invalidResponse) }
            onEvent(.answered(credentials))
        case "candex_relay":
            if let candidate = try? decoder.decode(IncomingEnvelope<Candidate>.self, from: data).payload.data {
                onEvent(.candidate(candidate))
            }
        case "close":
            let reason = (try? decoder.decode(IncomingEnvelope<Close>.self, from: data))?.payload.reason
            switch reason {
            case "HOST_NOT_FOUND": fail(.hostNotFound)
            case "USER_UNCONFIRMED": fail(.accountUnconfirmed)
            default: fail(.signalingLost)
            }
        default:
            break
        }
    }

    private func fail(_ failure: StreamFailure) {
        guard !isClosed else { return }
        close()
        onEvent(.failed(failure))
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard !isClosed else { return }
        sendOffer()
    }
}
