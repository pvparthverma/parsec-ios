import Foundation

/// Opcodes used on the control data channel.
public enum ControlOpcode: UInt8, Sendable {
    case keyboard = 0
    case mouseButton = 1
    case mouseWheel = 2
    case mouseMotion = 3
    case gamepadButton = 4
    case gamepadAxis = 5
    case gamepadUnplug = 6
    case cursor = 9
    case abort = 10
    case initialize = 11
    case reinitialize = 13
    case shutter = 16
    case userData = 17
    case rumble = 20
    case encodeLatency = 21
    case releaseAll = 24
}

/// Channels carried inside a `userData` message.
public enum UserDataChannel: Int32, Sendable {
    case requestVideoConfig = 9
    case requestDisplays = 10
    case videoConfig = 11
    case displays = 12
}

/// A control packet: three big-endian 32-bit arguments, a one-byte opcode, then an optional body.
public struct ControlMessage: Equatable, Sendable {
    public static let headerSize = 13
    /// Anything larger than this is not a control message we understand.
    static let maximumSize = 1 << 20

    public var opcode: UInt8
    public var a: Int32
    public var b: Int32
    public var c: Int32
    public var body: Data

    public init(_ opcode: ControlOpcode, _ a: Int32 = 0, _ b: Int32 = 0, _ c: Int32 = 0, body: Data = Data()) {
        self.opcode = opcode.rawValue
        self.a = a
        self.b = b
        self.c = c
        self.body = body
    }

    public init?(decoding data: Data) {
        guard data.count >= Self.headerSize, data.count <= Self.maximumSize else { return nil }
        a = data.bigEndian(Int32.self, at: 0)
        b = data.bigEndian(Int32.self, at: 4)
        c = data.bigEndian(Int32.self, at: 8)
        opcode = data[data.startIndex + 12]
        body = Data(data.dropFirst(Self.headerSize))
    }

    public var kind: ControlOpcode? { ControlOpcode(rawValue: opcode) }

    public func encoded() -> Data {
        var data = Data(capacity: Self.headerSize + body.count)
        for value in [a, b, c] {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        data.append(opcode)
        data.append(body)
        return data
    }

    /// Text bodies are NUL-terminated, with the terminator counted in the length.
    package static func text(_ opcode: ControlOpcode, id: Int32 = 0, _ string: String) -> ControlMessage {
        var body = Data(string.utf8)
        body.append(0)
        return ControlMessage(opcode, Int32(body.count), id, 0, body: body)
    }

    /// The JSON payload of a text body, with the terminator removed.
    package var textBody: Data? {
        guard a > 0, Int(a) <= body.count else { return nil }
        var bytes = body.prefix(Int(a))
        if bytes.last == 0 { bytes = bytes.dropLast() }
        return Data(bytes)
    }
}

// MARK: - Outgoing messages

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case h264
    case hevc

    /// Decoder capability flags sent when a stream starts or restarts.
    var decoderFlags: Int32 { self == .hevc ? 9 : 8 }
}

public enum MouseButton: Int32, Sendable, CaseIterable {
    case left = 1
    case middle = 2
    case right = 3
    case back = 4
    case forward = 5
}

public enum GamepadButton: Int32, Sendable, CaseIterable {
    case a, b, x, y, back, guide, start, leftStick, rightStick
    case leftShoulder, rightShoulder, dpadUp, dpadDown, dpadLeft, dpadRight
}

public enum GamepadAxis: Int32, Sendable, CaseIterable {
    case leftX, leftY, rightX, rightY, leftTrigger, rightTrigger
}

extension ControlMessage {
    public static func key(_ code: Int32, down: Bool) -> Self { .init(.keyboard, code, 0, down ? 1 : 0) }
    public static func button(_ button: MouseButton, down: Bool) -> Self { .init(.mouseButton, button.rawValue, down ? 1 : 0) }
    public static func wheel(x: Int32, y: Int32) -> Self { .init(.mouseWheel, x, y) }
    public static func move(toX x: Int32, y: Int32) -> Self { .init(.mouseMotion, 0, x, y) }
    public static func move(byX x: Int32, y: Int32) -> Self { .init(.mouseMotion, 1, x, y) }
    public static func gamepad(_ id: Int32, button: GamepadButton, down: Bool) -> Self {
        .init(.gamepadButton, button.rawValue, down ? 1 : 0, id)
    }
    public static func gamepad(_ id: Int32, axis: GamepadAxis, value: Int32) -> Self {
        .init(.gamepadAxis, axis.rawValue, value, id)
    }
    public static func gamepadUnplugged(_ id: Int32) -> Self { .init(.gamepadUnplug, 0, 0, id) }
    public static let releaseAll = ControlMessage(.releaseAll)
    public static let disconnect = ControlMessage(.abort)

    static func startStream(codec: VideoCodec, framesPerSecond: Int) -> Self {
        let options: [String: Int] = [
            "_version": 1, "_max_w": 60000, "_max_h": 60000, "_flags": Int(codec.decoderFlags),
            // Zero keeps whatever resolution the host is already using.
            "resolutionX": 0, "resolutionY": 0, "refreshRate": framesPerSecond,
            // Zero asks for raw Annex B video, which VideoToolbox can take directly.
            "mediaContainer": 0,
        ]
        let json = (try? JSONSerialization.data(withJSONObject: options, options: .sortedKeys)) ?? Data("{}".utf8)
        return .text(.initialize, String(decoding: json, as: UTF8.self))
    }

    /// Restarts the encoder, which also produces a fresh keyframe.
    static func restartStream(codec: VideoCodec) -> Self { .init(.reinitialize, 0, codec.decoderFlags, 1) }

    static let requestVideoConfig = text(.userData, id: UserDataChannel.requestVideoConfig.rawValue, "")
    static let requestDisplays = text(.userData, id: UserDataChannel.requestDisplays.rawValue, "")
}

// MARK: - Incoming messages

public struct CursorUpdate: Equatable, Sendable {
    /// Position in stream pixels.
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var hotX: Int
    public var hotY: Int
    /// Encoded image, present only when the cursor's shape changed.
    public var image: Data?
    /// The host wants relative motion, as it does inside most 3D games.
    public var isRelative: Bool
    public var isHidden: Bool

    /// The fixed cursor record is 21 bytes long and begins right after the header.
    static let recordSize = 34

    init?(_ message: ControlMessage) {
        guard message.kind == .cursor, message.body.count >= Self.recordSize - ControlMessage.headerSize else { return nil }
        let body = message.body
        func field(_ offset: Int) -> Int { Int(body.bigEndian(UInt16.self, at: offset - ControlMessage.headerSize)) }
        let imageSize = Int(body.bigEndian(Int32.self, at: 16 - ControlMessage.headerSize))
        let available = body.count - (Self.recordSize - ControlMessage.headerSize)
        guard imageSize >= 0, imageSize <= available else { return nil }
        width = field(20)
        height = field(22)
        x = field(24)
        y = field(26)
        hotX = field(28)
        hotY = field(30)
        let flags = field(32)
        isRelative = flags & 0x100 != 0
        isHidden = flags & 0x200 != 0
        image = imageSize > 0 ? Data(body.dropFirst(Self.recordSize - ControlMessage.headerSize).prefix(imageSize)) : nil
    }

    public init(x: Int, y: Int, isRelative: Bool = false, isHidden: Bool = false) {
        self.x = x
        self.y = y
        width = 0
        height = 0
        hotX = 0
        hotY = 0
        image = nil
        self.isRelative = isRelative
        self.isHidden = isHidden
    }
}

extension Data {
    func bigEndian<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { T(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}
