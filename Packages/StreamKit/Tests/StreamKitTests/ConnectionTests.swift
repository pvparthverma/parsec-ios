import AVFoundation
import CoreMedia
import FakePC
import Testing
@testable import StreamKit

@MainActor
private final class Recorder {
    var phases: [StreamPhase] = []
    var failure: StreamFailure?
    var cursor: CursorUpdate?
    var displays: [HostDisplay] = []
    var selectedDisplay: String?
    var videoSize: CGSize = .zero
    var stats: StreamStats?
    var obscured = false

    func record(_ event: StreamEvent) {
        switch event {
        case .phase(let phase): phases.append(phase)
        case .ended(let failure): self.failure = failure
        case .cursor(let cursor): self.cursor = cursor
        case .displays(let list, let selected): (displays, selectedDisplay) = (list, selected)
        case .videoSize(let size): videoSize = size
        case .stats(let stats): self.stats = stats
        case .obscured(let value): obscured = value
        case .interrupted: break
        }
    }
}

private final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [CMSampleBuffer] = []
    func add(_ sample: CMSampleBuffer) { lock.withLock { samples.append(sample) } }
    var all: [CMSampleBuffer] { lock.withLock { samples } }
}

@MainActor
private func waitUntil(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@MainActor
private func makeClient(
    _ url: URL, _ recorder: Recorder, _ frames: FrameCounter = FrameCounter(), quality: StreamQuality = StreamQuality(),
    timeouts: StreamClient.Timeouts = .init()
) -> StreamClient {
    let client = StreamClient(
        token: "test-token", computerID: "peer-1", quality: quality, endpoints: ParsecEndpoints(api: url, signaling: url),
        timeouts: timeouts, playsAudio: false, onFrame: frames.add)
    client.onEvent = recorder.record
    return client
}

@Suite(.serialized) @MainActor
struct ConnectionTests {
    @Test func streamsFromAHostEndToEnd() async throws {
        let host = try FakePC()
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder(), frames = FrameCounter()
        let client = makeClient(url, recorder, frames, quality: StreamQuality(bitrate: 22, framesPerSecond: 60))
        client.start()

        #expect(await waitUntil { frames.all.count >= 20 && recorder.stats != nil && recorder.displays.count == 2 })
        #expect(recorder.failure == nil)
        #expect(recorder.phases == [.contacting, .awaitingApproval, .linking, .starting, .streaming])
        #expect(recorder.videoSize == CGSize(width: 640, height: 360))
        #expect(recorder.stats?.codec == .h264)
        #expect(recorder.displays == [HostDisplay(id: "DISPLAY-A", name: "Main"), HostDisplay(id: "DISPLAY-B", name: "Side")])
        #expect(recorder.selectedDisplay == "DISPLAY-A")

        // The offer names the right computer and asks for WebRTC.
        #expect(host.offerPayload["to"] as? String == "peer-1")
        #expect((host.offerPayload["data"] as? [String: Any])?["mode"] as? Int == 2)
        #expect(host.actions.contains("candex"))

        // Opening messages arrive in order, and start by clearing stuck input.
        let opening = host.messages.prefix(2).map(\.kind)
        #expect(opening == [.releaseAll, .initialize])

        // Quality is merged into the host's own configuration.
        let config = try #require(host.messages.last { $0.b == UserDataChannel.videoConfig.rawValue }?.textBody)
        let root = try #require(try JSONSerialization.jsonObject(with: config) as? [String: Any])
        let video = try #require((root["video"] as? [[String: Any]])?.first)
        #expect(video["encoderMaxBitrate"] as? Int == 22)
        #expect(video["extra"] as? String == "keep")
        #expect(root["other"] as? Int == 7)
        #expect(video["resolutionX"] == nil)

        // Input reaches the host byte for byte.
        client.send(.move(toX: 321, y: 123))
        client.send(.key(Key.enter.rawValue, down: true))
        #expect(await waitUntil { host.messages.suffix(2) == [.move(toX: 321, y: 123), .key(40, down: true)] })

        client.select(displayID: "DISPLAY-B")
        #expect(await waitUntil { recorder.selectedDisplay == "DISPLAY-B" })

        host.send(ControlMessage(.shutter, 1))
        #expect(await waitUntil { recorder.obscured })

        client.stop()
        #expect(await waitUntil { host.messages.suffix(2).map(\.kind) == [.releaseAll, .abort] })
        #expect(recorder.failure == nil)
    }

    @Test func framesDecodeToPictures() async throws {
        let host = try FakePC()
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder(), frames = FrameCounter()
        let client = makeClient(url, recorder, frames)
        client.start()
        #expect(await waitUntil { frames.all.count >= 10 })
        client.stop()
        #expect(try decodedFrameCount(frames.all) == frames.all.count)
    }

    @Test func switchesToHEVCDuringASession() async throws {
        let host = try FakePC()
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder(), frames = FrameCounter()
        let client = makeClient(url, recorder, frames)
        client.start()
        #expect(await waitUntil { recorder.stats?.codec == .h264 })
        client.apply(StreamQuality(codec: .hevc))
        #expect(await waitUntil { recorder.stats?.codec == .hevc && (recorder.stats?.framesPerSecond ?? 0) > 5 })
        client.stop()
        #expect(recorder.failure == nil)
        let hevc = frames.all.filter { $0.formatDescription?.mediaSubType == .hevc }
        #expect(!hevc.isEmpty)
        #expect(try decodedFrameCount(hevc) == hevc.count)
    }

    @Test func reportsWhyTheHostHungUp() async throws {
        let host = try FakePC()
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder()
        let client = makeClient(url, recorder)
        client.start()
        #expect(await waitUntil { recorder.phases.last == .streaming })
        host.send(ControlMessage(.abort, 5))
        #expect(await waitUntil { recorder.failure == .endedByHost(5) })
    }

    @Test(arguments: [(FakePC.Behavior.decline, StreamFailure.declined), (.notFound, .hostNotFound)])
    func explainsRefusals(behavior: FakePC.Behavior, expected: StreamFailure) async throws {
        let host = try FakePC(behavior)
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder()
        let client = makeClient(url, recorder)
        client.start()
        #expect(await waitUntil { recorder.failure == expected })
    }

    @Test func givesUpAndWithdrawsWhenNobodyAnswers() async throws {
        let host = try FakePC(.ignore)
        let url = await host.start()
        defer { host.stop() }
        let recorder = Recorder()
        let client = makeClient(url, recorder, timeouts: .init(approval: 0.4, linking: 5))
        client.start()
        #expect(await waitUntil { recorder.failure == .approvalTimedOut })
        #expect(await waitUntil { host.actions.last == "offer_cancel" })
    }

    @Test func reportsAnUnreachableServer() async {
        let recorder = Recorder()
        let client = makeClient(URL(string: "ws://127.0.0.1:9/")!, recorder)
        client.start()
        #expect(await waitUntil { recorder.failure == .signalingLost })
    }
}
