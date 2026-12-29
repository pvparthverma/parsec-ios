import AVFoundation

enum OpusPacket {
    /// Samples per channel at 48 kHz, read from the packet's first bytes (RFC 6716, section 3.1).
    static func frameCount(_ packet: Data) -> Int? {
        guard let toc = packet.first else { return nil }
        let configuration = Int(toc >> 3)
        let samples = switch configuration {
        case 16...: 120 << (configuration & 3)
        case 12...: 480 << (configuration & 1)
        default: [480, 960, 1920, 2880][configuration & 3]
        }
        let frames: Int
        switch toc & 3 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default:
            guard packet.count > 1 else { return nil }
            frames = Int(packet[packet.startIndex + 1] & 0x3F)
        }
        let total = samples * frames
        // Opus caps a packet at 120 ms.
        return total > 0 && total <= 5760 ? total : nil
    }
}

final class OpusDecoder {
    static let sampleRate = 48_000.0

    let outputFormat = AVAudioFormat(standardFormatWithSampleRate: OpusDecoder.sampleRate, channels: 2)!
    private var converter: AVAudioConverter?
    private var framesPerPacket = 0

    func decode(_ packet: Data) -> AVAudioPCMBuffer? {
        guard let frames = OpusPacket.frameCount(packet), let converter = converter(for: frames) else { return nil }
        let input = AVAudioCompressedBuffer(format: converter.inputFormat, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))

        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    private func converter(for frames: Int) -> AVAudioConverter? {
        if let converter, frames == framesPerPacket { return converter }
        var description = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(frames), mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &description) else { return nil }
        converter = AVAudioConverter(from: input, to: outputFormat)
        framesPerPacket = frames
        return converter
    }
}

/// Plays decoded audio with a short buffer: enough to hide network jitter, not enough to notice.
final class AudioOutput {
    private static let cushion = AVAudioFrameCount(OpusDecoder.sampleRate * 0.040)
    private static let limit = Int(OpusDecoder.sampleRate * 0.180)

    private let decoder = OpusDecoder()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "arcsecond.audio", qos: .userInteractive)
    private var queuedFrames = 0
    private var isRunning = false
    private var observer: NSObjectProtocol?
    private var volume: Float = 1

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: decoder.outputFormat)
        // Headphones coming or going stops the engine; the next packet restarts it.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            queue.async { self.isRunning = false }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func setVolume(_ volume: Float) {
        queue.async {
            self.volume = volume
            self.engine.mainMixerNode.outputVolume = volume
        }
    }

    func play(_ packet: Data) {
        queue.async { self.schedule(packet) }
    }

    func stop() {
        queue.async {
            self.player.stop()
            self.engine.stop()
            self.isRunning = false
            self.queuedFrames = 0
        }
    }

    private func schedule(_ packet: Data) {
        // Decode even when the result is dropped, since Opus carries state between packets.
        guard let buffer = decoder.decode(packet), startIfNeeded(), queuedFrames < Self.limit else { return }
        if queuedFrames == 0, let silence = AVAudioPCMBuffer(pcmFormat: decoder.outputFormat, frameCapacity: Self.cushion) {
            silence.frameLength = Self.cushion
            for channel in 0..<Int(decoder.outputFormat.channelCount) {
                silence.floatChannelData?[channel].update(repeating: 0, count: Int(Self.cushion))
            }
            enqueue(silence)
        }
        enqueue(buffer)
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        queuedFrames += frames
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            guard let self else { return }
            queue.async { self.queuedFrames = max(0, self.queuedFrames - frames) }
        }
    }

    private func startIfNeeded() -> Bool {
        if isRunning, engine.isRunning { return true }
        do {
            player.stop()
            queuedFrames = 0
            try engine.start()
            engine.mainMixerNode.outputVolume = volume
            player.play()
            isRunning = true
        } catch {
            isRunning = false
        }
        return isRunning
    }
}
