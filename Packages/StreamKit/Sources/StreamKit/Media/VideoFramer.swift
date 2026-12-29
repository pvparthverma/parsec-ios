import CoreMedia
import Foundation

/// Finds NAL units in an Annex B byte stream.
enum AnnexB {
    /// Offsets of each unit's payload, without its start code.
    static func units(in bytes: UnsafeRawBufferPointer) -> [Range<Int>] {
        var units: [Range<Int>] = []
        var payloadStart: Int?
        var index = 0
        let count = bytes.count
        while index + 2 < count {
            // The third byte decides how far it's safe to skip, so most of the
            // payload is examined only once every three bytes.
            let third = bytes[index + 2]
            if third > 1 {
                index += 3
            } else if third == 1, bytes[index] == 0, bytes[index + 1] == 0 {
                if let start = payloadStart { append(start, index, bytes, &units) }
                payloadStart = index + 3
                index += 3
            } else {
                index += 1
            }
        }
        if let start = payloadStart { append(start, count, bytes, &units) }
        return units
    }

    private static func append(_ start: Int, _ end: Int, _ bytes: UnsafeRawBufferPointer, _ units: inout [Range<Int>]) {
        var end = end
        // Drop the zero that belongs to a following four-byte start code, plus any padding.
        while end > start, bytes[end - 1] == 0 { end -= 1 }
        if end > start { units.append(start..<end) }
    }
}

/// Turns raw encoder output into sample buffers the display layer can decode in hardware.
final class VideoFramer {
    enum Output {
        case frame(CMSampleBuffer, isKeyframe: Bool)
        /// Nothing can be shown until the host sends a keyframe.
        case needsKeyframe
        /// Parameter sets or metadata only.
        case nothing
    }

    private(set) var codec: VideoCodec?
    private(set) var dimensions: CGSize = .zero
    private var format: CMVideoFormatDescription?
    private var parameterSets: [UInt8: Data] = [:]
    private var waitingForKeyframe = true

    func reset() {
        codec = nil
        format = nil
        parameterSets.removeAll()
        waitingForKeyframe = true
    }

    /// Call after dropping a frame or flushing the decoder.
    func waitForKeyframe() { waitingForKeyframe = true }

    func push(_ packet: Data) -> Output {
        packet.withUnsafeBytes { bytes in
            let units = AnnexB.units(in: bytes)
            guard !units.isEmpty else { return .needsKeyframe }
            detectCodec(bytes, units)
            guard let codec else { return .needsKeyframe }

            var picture: [Range<Int>] = []
            var isKeyframe = false
            var parametersChanged = false
            for unit in units {
                let type = codec.unitType(bytes[unit.lowerBound])
                if codec.parameterTypes.contains(type) {
                    let data = Data(bytes[unit])
                    if parameterSets[type] != data {
                        parameterSets[type] = data
                        parametersChanged = true
                    }
                } else if !codec.isDelimiter(type) {
                    picture.append(unit)
                    if codec.isKeyframe(type) { isKeyframe = true }
                }
            }

            if parametersChanged || format == nil { updateFormat(codec) }
            guard !picture.isEmpty else { return .nothing }
            guard let format, isKeyframe || !waitingForKeyframe else { return .needsKeyframe }
            guard let sample = makeSample(bytes, picture, format, isKeyframe) else { return .needsKeyframe }
            waitingForKeyframe = false
            return .frame(sample, isKeyframe: isKeyframe)
        }
    }

    /// The host can switch codecs mid-stream, and does so when it can't encode the one we asked for.
    private func detectCodec(_ bytes: UnsafeRawBufferPointer, _ units: [Range<Int>]) {
        guard let first = units.first(where: { VideoCodec.identify(bytes[$0]) != nil }),
              let found = VideoCodec.identify(bytes[first]), found != codec else { return }
        reset()
        codec = found
    }

    private func updateFormat(_ codec: VideoCodec) {
        let sets = codec.parameterTypes.compactMap { parameterSets[$0] }
        guard sets.count == codec.parameterTypes.count else { return }
        guard let description = codec.formatDescription(parameterSets: sets) else { return }
        format = description
        dimensions = CMVideoFormatDescriptionGetPresentationDimensions(
            description, usePixelAspectRatio: false, useCleanAperture: true)
    }

    /// Rewrites start codes as four-byte lengths.
    private func makeSample(
        _ bytes: UnsafeRawBufferPointer, _ units: [Range<Int>], _ format: CMVideoFormatDescription, _ isKeyframe: Bool
    ) -> CMSampleBuffer? {
        let size = units.reduce(0) { $0 + 4 + $1.count }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block else { return nil }

        var destination: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(
            block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &destination) == noErr,
            let destination, let source = bytes.baseAddress else { return nil }
        var cursor = UnsafeMutableRawPointer(destination)
        for unit in units {
            cursor.storeBytes(of: UInt32(unit.count).bigEndian, as: UInt32.self)
            cursor += 4
            cursor.copyMemory(from: source + unit.lowerBound, byteCount: unit.count)
            cursor += unit.count
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sampleSize = size
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
            sampleBufferOut: &sample) == noErr, let sample else { return nil }

        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
           let attachments = list.first {
            // Live video: show each frame as soon as it's decoded.
            attachments[kCMSampleAttachmentKey_DisplayImmediately] = true
            attachments[kCMSampleAttachmentKey_NotSync] = !isKeyframe
        }
        return sample
    }
}

private extension VideoCodec {
    /// In the order CoreMedia expects them.
    var parameterTypes: [UInt8] { self == .hevc ? [32, 33, 34] : [7, 8] }

    func unitType(_ header: UInt8) -> UInt8 { self == .hevc ? (header >> 1) & 0x3F : header & 0x1F }

    func isKeyframe(_ type: UInt8) -> Bool { self == .hevc ? (16...21).contains(type) : type == 5 }

    func isDelimiter(_ type: UInt8) -> Bool { self == .hevc ? type == 35 : type == 9 }

    /// Only a sequence parameter set identifies the codec with confidence.
    static func identify(_ unit: Slice<UnsafeRawBufferPointer>) -> VideoCodec? {
        guard unit.count > 3 else { return nil }
        let first = unit[unit.startIndex], second = unit[unit.startIndex + 1]
        // HEVC headers are two bytes: layer 0, and a non-zero temporal ID.
        if first == 0x40 || first == 0x42, second == 0x01 { return .hevc }
        if first & 0x9F == 7, first & 0x60 != 0 { return .h264 }
        return nil
    }

    func formatDescription(parameterSets: [Data]) -> CMVideoFormatDescription? {
        // Copy into one allocation so every pointer stays valid for the call.
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: parameterSets.reduce(0) { $0 + $1.count })
        defer { storage.deallocate() }
        var pointers: [UnsafePointer<UInt8>] = []
        var offset = 0
        for set in parameterSets {
            set.copyBytes(to: storage + offset, count: set.count)
            pointers.append(UnsafePointer(storage + offset))
            offset += set.count
        }
        let sizes = parameterSets.map(\.count)
        var description: CMVideoFormatDescription?
        let status = switch self {
        case .h264:
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sizes.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
        case .hevc:
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sizes.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
        }
        return status == noErr ? description : nil
    }
}
