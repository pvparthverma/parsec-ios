import Foundation

public struct HostDisplay: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct StreamResolution: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// What the viewer asks the host for.
public struct StreamQuality: Codable, Equatable, Sendable {
    public var codec: VideoCodec
    /// Megabits per second.
    public var bitrate: Int
    public var framesPerSecond: Int
    /// `nil` leaves the PC's own resolution alone.
    public var resolution: StreamResolution?

    public init(codec: VideoCodec = .h264, bitrate: Int = 15, framesPerSecond: Int = 60, resolution: StreamResolution? = nil) {
        self.codec = codec
        self.bitrate = bitrate
        self.framesPerSecond = framesPerSecond
        self.resolution = resolution
    }
}

/// The host's video configuration.
///
/// It holds more fields than this app knows about, so the original JSON is kept
/// and edits are merged into it. Sending back a partial object would reset the rest.
struct HostVideoConfig {
    private var root: [String: Any]
    private var videos: [[String: Any]]

    init?(json: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let videos = root["video"] as? [[String: Any]], !videos.isEmpty else { return nil }
        self.root = root
        self.videos = videos
    }

    var output: String? { videos[0]["output"] as? String }

    func message(applying quality: StreamQuality, display: String?) -> ControlMessage? {
        var root = root
        var videos = videos
        videos[0]["encoderMaxBitrate"] = quality.bitrate
        videos[0]["encoderFPS"] = quality.framesPerSecond
        if let display { videos[0]["output"] = display }
        for index in videos.indices {
            // Without an explicit choice, leave out the resolution so the host's
            // desktop doesn't change size just because someone connected.
            videos[index]["resolutionX"] = nil
            videos[index]["resolutionY"] = nil
        }
        if let resolution = quality.resolution {
            videos[0]["resolutionX"] = resolution.width
            videos[0]["resolutionY"] = resolution.height
        }
        root["video"] = videos
        guard let json = try? JSONSerialization.data(withJSONObject: root, options: .sortedKeys) else { return nil }
        return .text(.userData, id: UserDataChannel.videoConfig.rawValue, String(decoding: json, as: UTF8.self))
    }
}

extension HostDisplay {
    static func list(from json: Data) -> [HostDisplay]? {
        guard let entries = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        return entries.prefix(32).compactMap { entry in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            let name = [entry["name"], entry["adapterName"]]
                .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return HostDisplay(id: id, name: name ?? id)
        }
    }
}
