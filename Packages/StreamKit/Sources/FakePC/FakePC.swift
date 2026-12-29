import AVFoundation
import Foundation
import Network
import StreamKit
import WebRTC

/// A pretend PC running Parsec: a local signalling server and a real WebRTC peer.
public final class FakePC: NSObject {
    public enum Behavior: Sendable { case accept, decline, notFound, ignore }

    /// Draws the picture and reacts to input.
    public let desktop: FakeDesktop
    /// Called for every control message received.
    public var onMessage: ((ControlMessage) -> Void)?

    private let queue = DispatchQueue(label: "fakepc")
    private let behavior: Behavior
    private let playsSound: Bool
    private let listener: NWListener
    private var socket: NWConnection?
    private var peer: RTCPeerConnection?
    private var channels: [Int32: RTCDataChannel] = [:]
    private var attemptID = ""
    private var encoder: AnnexBEncoder?
    private var timers: [DispatchSourceTimer] = []

    private var receivedMessages: [ControlMessage] = []
    private var receivedActions: [String] = []
    private var receivedOffer: [String: Any] = [:]
    public var messages: [ControlMessage] { queue.sync { receivedMessages } }
    public var actions: [String] { queue.sync { receivedActions } }
    public var offerPayload: [String: Any] { queue.sync { receivedOffer } }

    static let videoConfig = #"{"video":[{"output":"DISPLAY-A","encoderMaxBitrate":50,"encoderFPS":0,"resolutionX":2560,"resolutionY":1440,"extra":"keep"}],"other":7}"#
    static let displayList = #"[{"id":"DISPLAY-A","name":"Main"},{"id":"DISPLAY-B","name":"","adapterName":"Side"}]"#

    public init(
        _ behavior: Behavior = .accept, port: UInt16? = nil, size: CGSize = CGSize(width: 640, height: 360),
        loopbackOnly: Bool = true, playsSound: Bool = false
    ) throws {
        if loopbackOnly { PeerLink.stayOnThisMachine() }
        self.behavior = behavior
        self.playsSound = playsSound
        desktop = FakeDesktop(size: size)
        let options = NWProtocolWebSocket.Options()
        options.setClientRequestHandler(queue) { protocols, _ in .init(status: .accept, subprotocol: protocols.first) }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters, on: port.flatMap(NWEndpoint.Port.init) ?? .any)
        super.init()
    }

    @discardableResult
    public func start() async -> URL {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state, let port = listener.port {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "ws://127.0.0.1:\(port.rawValue)/")!)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                endSession()
                socket = connection
                connection.start(queue: queue)
                receive(connection)
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        queue.sync {
            endSession()
            listener.cancel()
        }
    }

    public func send(_ message: ControlMessage) { queue.async { self.transmit(message.encoded(), on: 0) } }

    private func endSession() {
        timers.forEach { $0.cancel() }
        timers.removeAll()
        encoder = nil
        peer?.close()
        peer = nil
        channels.removeAll()
        socket?.cancel()
        socket = nil
    }

    // MARK: Signalling

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { handle(json) }
            receive(connection)
        }
    }

    private func reply(_ action: String, _ payload: [String: Any]) {
        var payload = payload
        payload["attempt_id"] = attemptID
        guard let data = try? JSONSerialization.data(withJSONObject: ["action": action, "version": 1, "payload": payload]) else { return }
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        socket?.send(content: data, contentContext: context, completion: .idempotent)
    }

    private func handle(_ json: [String: Any]) {
        guard let action = json["action"] as? String, let payload = json["payload"] as? [String: Any] else { return }
        receivedActions.append(action)
        attemptID = payload["attempt_id"] as? String ?? ""
        let data = payload["data"] as? [String: Any] ?? [:]
        switch action {
        case "offer":
            receivedOffer = payload
            switch behavior {
            case .ignore: break
            case .decline: reply("answer_relay", ["approved": false])
            case .notFound: reply("close", ["reason": "HOST_NOT_FOUND"])
            case .accept: answer(data["creds"] as? [String: String] ?? [:])
            }
        case "candex":
            guard data["sync"] as? Bool == false, let ip = data["ip"] as? String, let port = data["port"] as? Int else { return }
            let line = "candidate:1 1 udp 2113937151 \(ip) \(port) typ host"
            peer?.add(RTCIceCandidate(sdp: line, sdpMLineIndex: 0, sdpMid: "0")) { _ in }
        default: break
        }
    }

    // MARK: Peer

    private func answer(_ creds: [String: String]) {
        guard let ufrag = creds["ice_ufrag"], let password = creds["ice_pwd"], let fingerprint = creds["fingerprint"] else { return }
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let peer = PeerLink.factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else { return }
        self.peer = peer
        for (id, label) in [(Int32(0), "control"), (1, "video"), (2, "audio")] {
            let options = RTCDataChannelConfiguration()
            options.isNegotiated = true
            options.channelId = id
            channels[id] = peer.dataChannel(forLabel: label, configuration: options)
            channels[id]?.delegate = self
        }
        let credentials = PeerCredentials(iceUfrag: ufrag, icePwd: password, fingerprint: fingerprint)
        let offer = SDP.answer(from: credentials, mid: "0", setup: "actpass")
        peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer)) { _ in
            peer.answer(for: constraints) { description, _ in
                guard let description, let own = SDP.credentials(in: description.sdp) else { return }
                peer.setLocalDescription(description) { _ in
                    self.queue.async {
                        self.reply("answer_relay", ["approved": true, "data": ["creds": [
                            "ice_ufrag": own.iceUfrag, "ice_pwd": own.icePwd, "fingerprint": own.fingerprint]]])
                    }
                }
            }
        }
    }

    private func handle(_ message: ControlMessage) {
        receivedMessages.append(message)
        onMessage?(message)
        desktop.handle(message)
        switch message.kind {
        case .initialize:
            let options = message.textBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            startEncoder(flags: options?["_flags"] as? Int ?? 0)
            startMedia()
        case .reinitialize: startEncoder(flags: Int(message.b))
        case .userData where message.b == UserDataChannel.requestVideoConfig.rawValue:
            transmit(ControlMessage.text(.userData, id: UserDataChannel.videoConfig.rawValue, Self.videoConfig).encoded(), on: 0)
        case .userData where message.b == UserDataChannel.requestDisplays.rawValue:
            transmit(ControlMessage.text(.userData, id: UserDataChannel.displays.rawValue, Self.displayList).encoded(), on: 0)
        default: break
        }
    }

    /// A new encoder starts with a keyframe. The lowest bit asks for HEVC.
    private func startEncoder(flags: Int) {
        let codec = flags & 1 == 1 ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        encoder = AnnexBEncoder(codec: codec, size: desktop.size) { [weak self] packet in
            self?.queue.async { self?.transmit(packet, on: 1) }
        }
    }

    private func startMedia() {
        guard timers.isEmpty else { return }
        every(1.0 / 30) { [weak self] in
            guard let self else { return }
            encoder?.encode(desktop.render())
        }

        if playsSound {
            let packets = TestTone.opusPackets(count: 100)
            var index = 0
            every(0.02) { [weak self] in
                self?.transmit(packets[index % packets.count], on: 2)
                index += 1
            }
        }
    }

    private func every(_ interval: Double, _ work: @escaping () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler(handler: work)
        timer.resume()
        timers.append(timer)
    }

    private func transmit(_ data: Data, on id: Int32) {
        channels[id]?.sendData(RTCDataBuffer(data: data, isBinary: true))
    }
}

extension FakePC: RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let parsed = SDP.candidate(candidate.sdp) else { return }
        queue.asyncAfter(deadline: .now() + 0.1) {
            // Real hosts use the IPv6-mapped form and numeric flags.
            let ip = parsed.ip.contains(":") ? parsed.ip : "::ffff:" + parsed.ip
            self.reply("candex_relay", ["data": ["ip": ip, "port": parsed.port, "from_stun": 0, "sync": 0, "lan": 1]])
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data, id = dataChannel.channelId
        queue.async {
            if id == 0, let message = ControlMessage(decoding: data) { self.handle(message) }
        }
    }

    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
