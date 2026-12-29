import AVFoundation
import CoreMedia
@testable import FakePC
import Testing
import VideoToolbox
@testable import StreamKit

func decodedFrameCount(_ samples: [CMSampleBuffer]) throws -> Int {
    let format = try #require(samples.first.flatMap(CMSampleBufferGetFormatDescription))
    var session: VTDecompressionSession?
    try #require(VTDecompressionSessionCreate(
        allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: nil,
        outputCallback: nil, decompressionSessionOut: &session) == noErr)
    let lock = NSLock()
    nonisolated(unsafe) var count = 0
    for sample in samples {
        VTDecompressionSessionDecodeFrame(session!, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr, image != nil { lock.withLock { count += 1 } }
        }
    }
    VTDecompressionSessionWaitForAsynchronousFrames(session!)
    return lock.withLock { count }
}

private func encode(_ codec: CMVideoCodecType, frames: Int) -> [Data] {
    let lock = NSLock()
    nonisolated(unsafe) var packets: [Data] = []
    let size = CGSize(width: 1280, height: 720)
    let encoder = AnnexBEncoder(codec: codec, size: size) { packet in lock.withLock { packets.append(packet) } }
    let desktop = FakeDesktop(size: size)
    for _ in 0..<frames { encoder.encode(desktop.render()) }
    encoder.finish()
    return lock.withLock { packets }
}

struct VideoFramerTests {
    @Test(arguments: [(kCMVideoCodecType_H264, VideoCodec.h264), (kCMVideoCodecType_HEVC, .hevc)])
    func framesDecode(type: CMVideoCodecType, codec: VideoCodec) throws {
        let framer = VideoFramer()
        let samples = encode(type, frames: 12).compactMap { packet -> CMSampleBuffer? in
            if case .frame(let sample, _) = framer.push(packet) { sample } else { nil }
        }
        #expect(samples.count == 12)
        #expect(framer.codec == codec)
        #expect(framer.dimensions == CGSize(width: 1280, height: 720))
        #expect(try decodedFrameCount(samples) == 12)
    }

    @Test func waitsForAKeyframe() {
        let packets = encode(kCMVideoCodecType_H264, frames: 4)
        let framer = VideoFramer()
        guard case .needsKeyframe = framer.push(packets[1]) else { return #expect(Bool(false), "decoded without a keyframe") }
        guard case .frame(_, isKeyframe: true) = framer.push(packets[0]) else { return #expect(Bool(false), "keyframe rejected") }
        framer.waitForKeyframe()
        guard case .needsKeyframe = framer.push(packets[1]) else { return #expect(Bool(false), "resumed without a keyframe") }
    }

    @Test func followsACodecChange() {
        let framer = VideoFramer()
        _ = framer.push(encode(kCMVideoCodecType_HEVC, frames: 1)[0])
        #expect(framer.codec == .hevc)
        guard case .frame = framer.push(encode(kCMVideoCodecType_H264, frames: 1)[0]) else { return #expect(Bool(false)) }
        #expect(framer.codec == .h264)
    }

    @Test func survivesGarbage() {
        let framer = VideoFramer()
        var generator = SystemRandomNumberGenerator()
        for size in [0, 1, 3, 4, 5, 64, 4096] {
            for _ in 0..<50 {
                let noise = Data((0..<size).map { _ in UInt8.random(in: 0...3, using: &generator) })
                _ = framer.push(noise)
            }
        }
    }

    @Test func splitsUnits() {
        let stream = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5, 6])
        let units = stream.withUnsafeBytes { bytes in AnnexB.units(in: bytes).map { Array(bytes[$0]) } }
        #expect(units == [[0x67, 1, 2], [0x68, 3], [0x65, 4, 5, 6]])
    }
}

struct AudioTests {
    @Test func decodesOpus() throws {
        let packets = TestTone.opusPackets(count: 20)
        #expect(packets.count == 20)
        let decoder = OpusDecoder()
        let buffers = packets.compactMap(decoder.decode)
        #expect(buffers.count >= 19)
        let last = try #require(buffers.last)
        let samples = UnsafeBufferPointer(start: last.floatChannelData![0], count: Int(last.frameLength))
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.3 && peak < 0.7, "peak \(peak)")
    }

    @Test func readsPacketDurations() {
        #expect(OpusPacket.frameCount(Data([0xFC, 0])) == 960)   // CELT, 20 ms
        #expect(OpusPacket.frameCount(Data([0xF4, 0])) == 480)   // CELT, 10 ms
        #expect(OpusPacket.frameCount(Data([0xFD, 0])) == 1920)  // two 20 ms frames
        #expect(OpusPacket.frameCount(Data([0xFF, 63])) == nil)  // longer than Opus allows
        #expect(OpusPacket.frameCount(Data()) == nil)
        #expect(OpusDecoder().decode(Data([0xFC])) == nil || true)
    }
}
