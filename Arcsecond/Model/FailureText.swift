import StreamKit

extension StreamFailure {
    /// What happened and what to do about it.
    func explanation(for computer: String) -> (title: String, detail: String) {
        switch self {
        case .sessionExpired:
            ("Signed out", "Your Parsec session ended. Sign in again to connect.")
        case .accountUnconfirmed:
            ("Confirm your email", "Parsec needs you to confirm your email address before you can connect.")
        case .hostNotFound:
            ("\(computer) is offline", "Check that it's awake and that Parsec is running on it.")
        case .declined:
            ("Connection declined", "\(computer) turned down the request.")
        case .approvalTimedOut:
            ("No answer from \(computer)", "It may be waiting for someone to accept the connection on its screen.")
        case .unreachable:
            ("Can't find a route to \(computer)",
             "A firewall or strict network may be in the way. Try another network, and check that Local Network is on for Arcsecond in Settings.")
        case .signalingLost:
            ("Can't reach Parsec", "Check your internet connection, then try again.")
        case .connectionLost:
            ("Connection lost", "The link to \(computer) dropped.")
        case .invalidResponse:
            ("Unexpected reply", "\(computer) sent something this app doesn't understand. Updating Parsec on it may help.")
        case .endedByHost(let code):
            switch code {
            case 4: ("\(computer) stopped sharing", "Parsec was closed on the PC.")
            case 5: ("Disconnected by \(computer)", "Someone at the PC ended this session.")
            case 11: ("\(computer) is full", "It has reached its limit of connected guests.")
            default: ("\(computer) ended the session", "Parsec's code for this is \(code).")
            }
        }
    }
}

extension StreamPhase {
    func description(for computer: String) -> String {
        switch self {
        case .contacting: "Contacting Parsec"
        case .awaitingApproval: "Waiting for \(computer) to accept"
        case .linking: "Finding the fastest route"
        case .starting, .streaming: "Starting the picture"
        }
    }
}
