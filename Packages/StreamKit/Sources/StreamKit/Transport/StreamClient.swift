import CoreMedia
import Foundation

public enum StreamFailure: Error, Equatable, Sendable {
    case sessionExpired
    case accountUnconfirmed
    case hostNotFound
    case declined
    /// Nobody answered the connection request.
    case approvalTimedOut
    /// Both sides agreed to connect but couldn't find a network path.
    case unreachable
    case signalingLost
    case connectionLost
    case invalidResponse
    /// The host closed the session with this status code.
    case endedByHost(Int)

    /// Worth trying again without asking.
    public var isTransient: Bool {
        switch self {
        case .signalingLost, .connectionLost, .unreachable: true
        default: false
        }
    }
}

public enum StreamPhase: Equatable, Sendable {
    /// Reaching Parsec's servers.
    case contacting
    /// The PC has the request. It may be showing a prompt.
    case awaitingApproval
    /// Looking for a route between the two devices.
    case linking
    /// Connected, waiting for the first picture.
    case starting
    case streaming
}

public struct StreamStats: Equatable, Sendable {
    public var framesPerSecond = 0
    public var megabitsPerSecond = 0.0
    public var roundTrip: Double?
    public var encodeTime: Double?
    public var codec: VideoCodec?

    public init() {}
}

public enum StreamEvent: Sendable {
    case phase(StreamPhase)
    case videoSize(CGSize)
    case cursor(CursorUpdate)
    /// Windows is on a secure screen the host can't share, such as a permission prompt.
    case obscured(Bool)
    case displays([HostDisplay], selected: String?)
    case interrupted(Bool)
    case stats(StreamStats)
    case ended(StreamFailure)
}

/// One connection to one computer.
///
/// All state lives on `queue`. Events arrive on the main actor, and video goes
/// straight to `onFrame` so the main thread never holds up a frame.
public final class StreamClient: @unchecked Sendable {
    @MainActor public var onEvent: ((StreamEvent) -> Void)?

    private let queue = DispatchQueue(label: "arcsecond.stream", qos: .userInteractive)
    private let token: String
    private let peerID: String
    private let endpoints: ParsecEndpoints
    private let timeouts: Timeouts
    private let onFrame: (CMSampleBuffer) -> Void

    private var signaling: Signaling?
    private var peer: PeerLink?
    private let framer = VideoFramer()
    private let audio: AudioOutput?
    private var quality: StreamQuality
    private var openChannels: Set<PeerLink.Channel> = []
    private var phase: StreamPhase?
    private var hasStarted = false
    private var isFinished = false
    private var deadline: DispatchWorkItem?

    private var hostConfig: HostVideoConfig?
    private var displays: [HostDisplay] = []
    private var chosenDisplay: String?
    private var hasAppliedQuality = false

    private var statsTimer: DispatchSourceTimer?
    private var stats = StreamStats()
    private var frameCount = 0
    private var byteCount = 0
    private var lastKeyframeRequest = DispatchTime(uptimeNanoseconds: 0)
    private var lastVideoSize: CGSize = .zero

    public struct Timeouts: Sendable {
        public var approval: TimeInterval
        public var linking: TimeInterval
        /// How long a dropped path gets to recover. WebRTC alone would wait about half a minute.
        public var silence: TimeInterval

        public init(approval: TimeInterval = 45, linking: TimeInterval = 20, silence: TimeInterval = 8) {
            self.approval = approval
            self.linking = linking
            self.silence = silence
        }
    }

    public init(
        token: String, computerID: String, quality: StreamQuality, endpoints: ParsecEndpoints = .live,
        timeouts: Timeouts = Timeouts(), playsAudio: Bool = true, onFrame: @escaping (CMSampleBuffer) -> Void
    ) {
        self.token = token
        peerID = computerID
        self.quality = quality
        self.endpoints = endpoints
        if endpoints.isLoopback { PeerLink.stayOnThisMachine() }
        self.timeouts = timeouts
        audio = playsAudio ? AudioOutput() : nil
        self.onFrame = onFrame
    }

    // MARK: - Session

    public func start() {
        queue.async { [self] in
            guard signaling == nil, !isFinished else { return }
            enter(.contacting)
            expire(after: timeouts.linking, as: .signalingLost)

            let signaling = Signaling(url: endpoints.signaling, token: token, peerID: peerID, queue: queue) { [weak self] in self?.handle($0) }
            let peer = PeerLink(stunServers: endpoints.stunServers, queue: queue) { [weak self] in self?.handle($0) }
            self.signaling = signaling
            self.peer = peer
            peer.makeOffer { [weak self] credentials in
                guard let self, !isFinished else { return }
                guard let credentials else { return finish(.connectionLost) }
                signaling.connect(offering: credentials)
            }
        }
    }

    /// Ends the session without reporting a failure.
    public func stop() {
        queue.async { [self] in tearDown() }
    }

    public func send(_ message: ControlMessage) {
        queue.async { [self] in transmit(message) }
    }

    public func apply(_ quality: StreamQuality) {
        queue.async { [self] in
            guard quality != self.quality else { return }
            let codecChanged = quality.codec != self.quality.codec
            self.quality = quality
            sendQuality()
            if codecChanged { restart() }
        }
    }

    public func select(displayID: String) {
        queue.async { [self] in
            guard displays.contains(where: { $0.id == displayID }) else { return }
            chosenDisplay = displayID
            sendQuality()
            reportDisplays()
            // Read it back, since the host has the final say.
            queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.transmit(.requestVideoConfig) }
        }
    }

    public func setVolume(_ volume: Float) { audio?.setVolume(volume) }

    public func requestKeyframe() {
        queue.async { [self] in
            framer.waitForKeyframe()
            restart()
        }
    }

    // MARK: - Connection

    private func handle(_ event: Signaling.Event) {
        guard !isFinished else { return }
        switch event {
        case .offerSent:
            enter(.awaitingApproval)
            expire(after: timeouts.approval, as: .approvalTimedOut)
        case .answered(let credentials):
            enter(.linking)
            expire(after: timeouts.linking, as: .unreachable)
            peer?.accept(credentials)
        case .candidate(let candidate):
            peer?.add(candidate)
        case .failed(let failure):
            // Once the peers are talking directly the introduction no longer matters.
            if !openChannels.contains(.control) { finish(failure) }
        }
    }

    private func handle(_ event: PeerLink.Event) {
        guard !isFinished else { return }
        switch event {
        case .localCandidate(let candidate):
            signaling?.send(candidate)
        case .opened(let channel):
            openChannels.insert(channel)
            beginStreamIfReady()
        case .received(.control, let data):
            if let message = ControlMessage(decoding: data) { handle(message) }
        case .received(.video, let data):
            receiveVideo(data)
        case .received(.audio, let data):
            audio?.play(data)
        case .interrupted(let isInterrupted):
            emit(.interrupted(isInterrupted))
            guard hasStarted else { return }
            if isInterrupted { expire(after: timeouts.silence, as: .connectionLost) } else { deadline?.cancel() }
        case .failed:
            finish(openChannels.contains(.control) ? .connectionLost : .unreachable)
        }
    }

    private func beginStreamIfReady() {
        guard !hasStarted, openChannels.isSuperset(of: [.control, .video]) else { return }
        hasStarted = true
        deadline?.cancel()
        enter(.starting)
        // Clear any keys or buttons a previous session left held down.
        transmit(.releaseAll)
        transmit(.startStream(codec: quality.codec, framesPerSecond: quality.framesPerSecond))
        transmit(.requestVideoConfig)
        transmit(.requestDisplays)
        startStats()
        checkForFirstFrame(attempt: 1)
    }

    /// Some hosts miss the first request while their encoder is still starting.
    private func checkForFirstFrame(attempt: Int) {
        queue.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, !isFinished, phase == .starting else { return }
            if attempt == 2, quality.codec == .hevc { quality.codec = .h264 }
            restart()
            if attempt < 4 { checkForFirstFrame(attempt: attempt + 1) }
        }
    }

    private func handle(_ message: ControlMessage) {
        switch message.kind {
        case .abort:
            finish(.endedByHost(Int(message.a)))
        case .cursor:
            if let cursor = CursorUpdate(message) { emit(.cursor(cursor)) }
        case .shutter:
            emit(.obscured(message.a != 0))
        case .encodeLatency:
            if message.b >= 0 { stats.encodeTime = Double(message.b) / 1000 }
        case .userData:
            guard let json = message.textBody else { return }
            switch UserDataChannel(rawValue: message.b) {
            case .videoConfig:
                guard let config = HostVideoConfig(json: json) else { return }
                hostConfig = config
                if !hasAppliedQuality {
                    hasAppliedQuality = true
                    sendQuality()
                }
                reportDisplays()
            case .displays:
                guard let list = HostDisplay.list(from: json) else { return }
                displays = list
                reportDisplays()
            default:
                break
            }
        default:
            break
        }
    }

    private func sendQuality() {
        guard let message = hostConfig?.message(applying: quality, display: chosenDisplay) else { return }
        transmit(message)
    }

    private func reportDisplays() {
        guard !displays.isEmpty else { return }
        emit(.displays(displays, selected: chosenDisplay ?? hostConfig?.output))
    }

    // MARK: - Video

    private func receiveVideo(_ data: Data) {
        byteCount += data.count
        switch framer.push(data) {
        case .frame(let sample, _):
            frameCount += 1
            if framer.dimensions != lastVideoSize {
                lastVideoSize = framer.dimensions
                emit(.videoSize(lastVideoSize))
            }
            onFrame(sample)
            if phase != .streaming { enter(.streaming) }
        case .needsKeyframe:
            restart()
        case .nothing:
            break
        }
    }

    /// Limited to one a second: each request costs a large frame, and answers take a moment to arrive.
    private func restart() {
        let now = DispatchTime.now()
        guard hasStarted, now.uptimeNanoseconds - lastKeyframeRequest.uptimeNanoseconds > 1_000_000_000 else { return }
        lastKeyframeRequest = now
        transmit(.restartStream(codec: quality.codec))
    }

    private func startStats() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            stats.framesPerSecond = frameCount
            stats.megabitsPerSecond = Double(byteCount) * 8 / 1_000_000
            stats.codec = framer.codec
            frameCount = 0
            byteCount = 0
            peer?.roundTripTime { [weak self] milliseconds in
                guard let self, !isFinished else { return }
                stats.roundTrip = milliseconds
                emit(.stats(stats))
            }
        }
        timer.resume()
        statsTimer = timer
    }

    // MARK: - Lifecycle

    private func transmit(_ message: ControlMessage) {
        guard !isFinished else { return }
        peer?.send(message.encoded(), on: .control)
    }

    private func enter(_ phase: StreamPhase) {
        guard self.phase != phase else { return }
        self.phase = phase
        emit(.phase(phase))
    }

    private func expire(after seconds: TimeInterval, as failure: StreamFailure) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finish(failure) }
        deadline = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finish(_ failure: StreamFailure) {
        guard !isFinished else { return }
        tearDown()
        emit(.ended(failure))
    }

    private func tearDown() {
        guard !isFinished else { return }
        if openChannels.contains(.control) {
            transmit(.releaseAll)
            transmit(.disconnect)
        } else {
            signaling?.cancelOffer()
        }
        isFinished = true
        deadline?.cancel()
        statsTimer?.cancel()
        audio?.stop()
        // Both messages above are still in flight. Closing now would discard them.
        let signaling = signaling, peer = peer
        self.signaling = nil
        self.peer = nil
        queue.asyncAfter(deadline: .now() + 0.25) {
            signaling?.close()
            peer?.close()
        }
    }

    private func emit(_ event: StreamEvent) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEvent?(event) } }
    }
}
