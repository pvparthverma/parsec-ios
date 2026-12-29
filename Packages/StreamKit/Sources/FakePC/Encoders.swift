import AVFoundation
import VideoToolbox

/// Encodes pictures to Annex B, the way a host does.
public final class AnnexBEncoder {
    public var forceKeyframe = true
    private var session: VTCompressionSession?
    private let isHEVC: Bool
    private let output: (Data) -> Void
    private var index: Int64 = 0

    public init(codec: CMVideoCodecType, size: CGSize, output: @escaping (Data) -> Void) {
        self.output = output
        isHEVC = codec == kCMVideoCodecType_HEVC
        VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: codec, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    }

    deinit { session.map(VTCompressionSessionInvalidate) }

    public func encode(_ picture: CVPixelBuffer?) {
        guard let session, let picture else { return }
        let options = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        forceKeyframe = false
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: CMTime(value: index, timescale: 30), duration: .invalid,
            frameProperties: options, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            guard status == noErr, let self, let sample, let packet = annexB(sample) else { return }
            output(packet)
        }
        index += 1
    }

    public func finish() {
        if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
    }

    private func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard let bytes = try? sample.dataBuffer?.dataBytes() else { return nil }
        let startCode = Data([0, 0, 0, 1])
        var result = Data()
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        if attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true, let format = CMSampleBufferGetFormatDescription(sample) {
            let read = isHEVC ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
            for index in 0..<(isHEVC ? 3 : 2) {
                var pointer: UnsafePointer<UInt8>?, size = 0
                _ = read(format, index, &pointer, &size, nil, nil)
                if let pointer { result += startCode + Data(bytes: pointer, count: size) }
            }
        }
        var offset = 0
        while offset + 4 <= bytes.count {
            let length = bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
            result += startCode + bytes[(offset + 4)..<(offset + 4 + length)]
            offset += 4 + length
        }
        return result
    }
}

public enum TestTone {
    /// A quiet 440 Hz tone as 20 ms Opus packets.
    public static func opusPackets(count: Int, amplitude: Float = 0.5) -> [Data] {
        let pcm = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        var description = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 960,
            mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let opus = AVAudioFormat(streamDescription: &description), let converter = AVAudioConverter(from: pcm, to: opus) else { return [] }
        var packets: [Data] = [], position = 0
        while packets.count < count {
            let output = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: converter.maximumOutputPacketSize)
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 960)!
                buffer.frameLength = 960
                for frame in 0..<960 {
                    let value = Float(sin(2 * .pi * 440 * Double(position + frame) / 48_000)) * amplitude
                    buffer.floatChannelData![0][frame] = value
                    buffer.floatChannelData![1][frame] = value
                }
                position += 960
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.byteLength > 0 else { break }
            packets.append(Data(bytes: output.data, count: Int(output.byteLength)))
        }
        return packets
    }
}
