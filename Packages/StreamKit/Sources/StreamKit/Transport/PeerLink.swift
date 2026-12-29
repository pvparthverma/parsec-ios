import Foundation
import WebRTC

/// The peer-to-peer connection: one ICE transport carrying three data channels.
package final class PeerLink: NSObject {
    enum Channel: Int32, CaseIterable {
        case control = 0
        case video = 1
        case audio = 2

        var label: String {
            switch self {
            case .control: "control"
            case .video: "video"
            case .audio: "audio"
            }
        }
    }

    enum Event {
        case localCandidate(PeerCandidate)
        case opened(Channel)
        case received(Channel, Data)
        /// The network path dropped but may still come back.
        case interrupted(Bool)
        case failed
    }

    package static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    /// Limits every connection to the loopback interface, for testing against a host on the same
    /// machine. That needs no local network permission and gives the same result anywhere.
    package static func stayOnThisMachine() { _ = loopbackOnly }

    private static let loopbackOnly: Void = {
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreLoopbackNetworkAdapter = false
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        factory.setOptions(options)
    }()

    private let queue: DispatchQueue
    private let onEvent: (Event) -> Void
    private var connection: RTCPeerConnection?
    private var channels: [Channel: RTCDataChannel] = [:]
    private var offer: RTCSessionDescription?
    private var mid = "0"
    private var pendingCandidates: [PeerCandidate] = []
    private var hasRemoteDescription = false
    private var sentEndOfCandidates = false
    private var isClosed = false

    /// `onEvent` is called on `queue`, and every method must be too.
    init(stunServers: [String], queue: DispatchQueue, onEvent: @escaping (Event) -> Void) {
        self.queue = queue
        self.onEvent = onEvent
        super.init()

        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        if !stunServers.isEmpty { configuration.iceServers = [RTCIceServer(urlStrings: stunServers)] }
        connection = Self.factory.peerConnection(
            with: configuration,
            constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
            delegate: self)

        for channel in Channel.allCases {
            let options = RTCDataChannelConfiguration()
            options.isNegotiated = true
            options.channelId = channel.rawValue
            options.isOrdered = true
            guard let dataChannel = connection?.dataChannel(forLabel: channel.label, configuration: options) else { continue }
            dataChannel.delegate = self
            channels[channel] = dataChannel
        }
    }

    func makeOffer(_ completion: @escaping (PeerCredentials?) -> Void) {
        guard let connection, channels.count == Channel.allCases.count else { return completion(nil) }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        connection.offer(for: constraints) { [weak self] description, _ in
            guard let self else { return }
            queue.async {
                guard !self.isClosed else { return }
                guard let description, let credentials = SDP.credentials(in: description.sdp) else { return completion(nil) }
                self.offer = description
                self.mid = SDP.attribute("mid", in: description.sdp) ?? "0"
                completion(credentials)
            }
        }
    }

    func accept(_ credentials: PeerCredentials) {
        guard let connection, let offer, !hasRemoteDescription else { return }
        // Setting the local description starts gathering, so it waits until the
        // host has agreed and candidates have somewhere to go.
        connection.setLocalDescription(offer) { [weak self] error in
            guard let self else { return }
            queue.async {
                guard !self.isClosed else { return }
                guard error == nil else { return self.fail() }
                let answer = RTCSessionDescription(type: .answer, sdp: SDP.answer(from: credentials, mid: self.mid))
                connection.setRemoteDescription(answer) { error in
                    self.queue.async {
                        guard !self.isClosed else { return }
                        guard error == nil else { return self.fail() }
                        self.hasRemoteDescription = true
                        self.pendingCandidates.forEach(self.apply)
                        self.pendingCandidates.removeAll()
                    }
                }
            }
        }
        // Gathering can stall on an unreachable interface. Don't keep the host waiting for it.
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.endCandidates() }
    }

    func add(_ candidate: PeerCandidate) {
        if hasRemoteDescription { apply(candidate) } else { pendingCandidates.append(candidate) }
    }

    @discardableResult
    func send(_ data: Data, on channel: Channel) -> Bool {
        guard let dataChannel = channels[channel], dataChannel.readyState == .open else { return false }
        return dataChannel.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    /// Round-trip time in milliseconds.
    func roundTripTime(_ completion: @escaping (Double?) -> Void) {
        guard let connection, !isClosed else { return completion(nil) }
        connection.statistics { [queue] report in
            let pair = report.statistics.values.first { entry in
                entry.type == "candidate-pair"
                    && entry.values["state"] as? String == "succeeded"
                    && entry.values["nominated"] as? Bool == true
            }
            let seconds = pair?.values["currentRoundTripTime"] as? Double
            queue.async { completion(seconds.map { $0 * 1000 }) }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        for channel in channels.values {
            channel.delegate = nil
            channel.close()
        }
        channels.removeAll()
        connection?.delegate = nil
        connection?.close()
        connection = nil
    }

    // MARK: -

    private func apply(_ candidate: PeerCandidate) {
        guard !candidate.sync, (1...65535).contains(candidate.port) else { return }
        // Hosts report IPv4 addresses in their IPv6-mapped form.
        let ip = candidate.ip.replacingOccurrences(of: "::ffff:", with: "")
        guard !ip.isEmpty, ip.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return }
        // A server-reflexive candidate has to carry a related address to parse.
        let type = candidate.fromStun ? "srflx raddr 0.0.0.0 rport 0" : "host"
        let line = "candidate:1 1 udp 2113937151 \(ip) \(candidate.port) typ \(type)"
        // One unusable address isn't fatal while others may still connect.
        connection?.add(RTCIceCandidate(sdp: line, sdpMLineIndex: 0, sdpMid: mid)) { _ in }
    }

    private func endCandidates() {
        guard !isClosed, !sentEndOfCandidates else { return }
        sentEndOfCandidates = true
        onEvent(.localCandidate(.endOfCandidates))
    }

    private func fail() {
        guard !isClosed else { return }
        onEvent(.failed)
    }

    private func perform(_ work: @escaping (PeerLink) -> Void) {
        queue.async { [weak self] in
            guard let self, !isClosed else { return }
            work(self)
        }
    }
}

extension PeerLink: RTCPeerConnectionDelegate {
    package func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let parsed = SDP.candidate(candidate.sdp) else { return }
        perform { link in
            if !link.sentEndOfCandidates { link.onEvent(.localCandidate(parsed)) }
        }
    }

    package func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete { perform { $0.endCandidates() } }
    }

    package func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        perform { link in
            switch newState {
            case .connected: link.onEvent(.interrupted(false))
            case .disconnected: link.onEvent(.interrupted(true))
            case .failed: link.fail()
            default: break
            }
        }
    }

    package func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    package func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    package func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    package func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    package func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    package func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    package func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

extension PeerLink: RTCDataChannelDelegate {
    package func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        guard let channel = Channel(rawValue: dataChannel.channelId) else { return }
        perform { link in
            if state == .open { link.onEvent(.opened(channel)) }
            if state == .closed, channel == .control { link.fail() }
        }
    }

    package func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let channel = Channel(rawValue: dataChannel.channelId) else { return }
        let data = buffer.data
        perform { $0.onEvent(.received(channel, data)) }
    }
}

package enum SDP {
    static func attribute(_ name: String, in sdp: String) -> String? {
        let prefix = "a=\(name):"
        // CRLF is a single Swift Character, so split on any newline.
        return sdp.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    package static func credentials(in sdp: String) -> PeerCredentials? {
        guard let ufrag = attribute("ice-ufrag", in: sdp), let password = attribute("ice-pwd", in: sdp),
              let fingerprint = attribute("fingerprint", in: sdp) else { return nil }
        return PeerCredentials(iceUfrag: ufrag, icePwd: password, fingerprint: fingerprint)
    }

    package static func answer(from credentials: PeerCredentials, mid: String, setup: String = "active") -> String {
        [
            "v=0", "o=- 1 2 IN IP4 127.0.0.1", "s=-", "t=0 0",
            "a=group:BUNDLE \(mid)", "a=msid-semantic: WMS *",
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "c=IN IP4 0.0.0.0",
            "a=ice-ufrag:\(credentials.iceUfrag)", "a=ice-pwd:\(credentials.icePwd)", "a=ice-options:trickle",
            "a=fingerprint:\(credentials.fingerprint)", "a=setup:\(setup)", "a=mid:\(mid)",
            "a=sctp-port:5000", "a=max-message-size:4194304", "",
        ].joined(separator: "\r\n")
    }

    /// `candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type> …`
    package static func candidate(_ line: String) -> PeerCandidate? {
        let fields = line.split(separator: " ")
        guard fields.count >= 8, fields[2].lowercased() == "udp", let port = Int(fields[5]) else { return nil }
        let address = String(fields[4])
        // mDNS names only resolve on the local network, and hosts don't look them up.
        guard !address.hasSuffix(".local") else { return nil }
        return PeerCandidate(ip: address, port: port, lan: fields[7] == "host", fromStun: fields[7] == "srflx", sync: false)
    }
}
