import Foundation

/// The servers a session depends on.
public struct ParsecEndpoints: Sendable {
    public var api: URL
    public var signaling: URL
    public var stunServers: [String]

    public init(api: URL, signaling: URL, stunServers: [String] = []) {
        self.api = api
        self.signaling = signaling
        self.stunServers = stunServers
    }

    /// Signalling runs on this machine, so the host does too.
    var isLoopback: Bool { signaling.host() == "127.0.0.1" }

    public static let live = ParsecEndpoints(
        api: URL(string: "https://kessel-api.parsec.app")!,
        signaling: URL(string: "wss://kessel-ws.parsec.app/?session_id=_&role=client&version=1&sdk_version=0")!,
        stunServers: ["stun:stun.parsec.gg:3478"])
}
