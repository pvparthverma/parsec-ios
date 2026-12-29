import Foundation
import Observation
import StreamKit

@MainActor @Observable
final class AppModel {
    enum SignInStep: Equatable { case credentials, twoFactor }

    private(set) var token: String?
    private(set) var account: Account?
    private(set) var computers: [Computer] = []
    private(set) var hasLoaded = false
    private(set) var loadError: String?

    var signInStep = SignInStep.credentials
    private(set) var signInError: String?
    private(set) var isSigningIn = false

    let endpoints: ParsecEndpoints
    let previews = PreviewStore()
    private let api: ParsecAPI
    private let defaults = UserDefaults.standard
    private static let knownKey = "knownComputers"

    init() {
        endpoints = Self.resolveEndpoints()
        api = ParsecAPI(baseURL: endpoints.api)
        token = Keychain.token
        computers = remembered().map { $0.offline() }
    }

    var isSignedIn: Bool { token != nil }

    // MARK: - Signing in

    func signIn(email: String, password: String, code: String?) async {
        guard !isSigningIn else { return }
        isSigningIn = true
        signInError = nil
        defer { isSigningIn = false }
        do {
            let token = try await api.signIn(email: email, password: password, code: code)
            Keychain.token = token
            hasLoaded = false
            self.token = token
            signInStep = .credentials
        } catch APIError.needsTwoFactorCode {
            signInStep = .twoFactor
        } catch let APIError.rejected(message) {
            signInError = message ?? "Parsec didn't accept that sign-in. Check your details and try again."
        } catch {
            signInError = Self.describe(error)
        }
    }

    func cancelTwoFactor() {
        signInStep = .credentials
        signInError = nil
    }

    func signOut() {
        Keychain.token = nil
        defaults.removeObject(forKey: Self.knownKey)
        previews.removeAll()
        token = nil
        account = nil
        computers = []
        hasLoaded = false
        loadError = nil
    }

    func sessionExpired() {
        signOut()
        signInError = "Your session ended. Sign in again to continue."
    }

    // MARK: - Computers

    func refresh() async {
        guard let token else { return }
        do {
            let current = try await api.computers(token: token)
            guard token == self.token else { return }
            // Parsec only lists machines it can reach, so remember the others
            // and show them as offline instead of letting them vanish.
            let missing = remembered().filter { known in !current.contains { $0.id == known.id } }.map { $0.offline() }
            computers = (current + missing).sorted {
                $0.isOnline == $1.isOnline ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.isOnline
            }
            remember(computers)
            loadError = nil
            hasLoaded = true
        } catch is CancellationError {
            return
        } catch APIError.sessionExpired {
            return sessionExpired()
        } catch {
            loadError = Self.describe(error)
            hasLoaded = true
        }
        if account == nil { account = try? await api.account(token: token) }
    }

    func forget(_ computer: Computer) {
        computers.removeAll { $0.id == computer.id }
        remember(computers)
        previews.remove(computer.id)
    }

    /// The owner's name, when a computer was shared by somebody else.
    func sharedBy(_ computer: Computer) -> String? {
        guard let account, let owner = computer.owner, let id = owner.id, id != account.id else { return nil }
        return owner.name
    }

    private func remembered() -> [Computer] {
        defaults.data(forKey: Self.knownKey).flatMap { try? JSONDecoder().decode([Computer].self, from: $0) } ?? []
    }

    private func remember(_ computers: [Computer]) {
        defaults.set(try? JSONEncoder().encode(computers), forKey: Self.knownKey)
    }

    // MARK: -

    static func describe(_ error: Error) -> String {
        switch error as? APIError {
        case .offline: "Can't reach Parsec. Check your internet connection."
        case .rateLimited: "Too many attempts. Wait a minute, then try again."
        case .unexpectedResponse(let status): "Parsec sent an unexpected reply (\(status)). Try again shortly."
        default: "Something went wrong. Try again."
        }
    }

    private static func resolveEndpoints() -> ParsecEndpoints {
        #if DEBUG
        // Points the app at `fakepc-cli`, for working on it without a real PC.
        let environment = ProcessInfo.processInfo.environment
        if let api = environment["ARCSECOND_API_URL"].flatMap(URL.init(string:)),
           let signaling = environment["ARCSECOND_SIGNALING_URL"].flatMap(URL.init(string:)) {
            return ParsecEndpoints(api: api, signaling: signaling)
        }
        #endif
        return .live
    }
}
