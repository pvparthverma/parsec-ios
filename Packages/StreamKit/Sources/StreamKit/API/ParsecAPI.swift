import Foundation

public struct Computer: Identifiable, Codable, Hashable, Sendable {
    public struct Owner: Codable, Hashable, Sendable {
        public let id: Int?
        public let name: String?
    }

    /// The peer ID used to connect.
    public let id: String
    public let name: String
    public let owner: Owner?
    public let isOnline: Bool
    public let guestCount: Int

    public init(id: String, name: String, owner: Owner? = nil, isOnline: Bool = true, guestCount: Int = 0) {
        self.id = id
        self.name = name
        self.owner = owner
        self.isOnline = isOnline
        self.guestCount = guestCount
    }

    public func offline() -> Computer {
        Computer(id: id, name: name, owner: owner, isOnline: false, guestCount: 0)
    }
}

public struct Account: Codable, Equatable, Sendable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

public enum APIError: Error, Equatable, Sendable {
    /// The password was accepted but the account needs a two-factor code.
    case needsTwoFactorCode
    /// Parsec refused, usually with an explanation worth showing.
    case rejected(String?)
    /// The saved session is no longer valid.
    case sessionExpired
    case rateLimited
    case offline
    case unexpectedResponse(Int)
}

public struct ParsecAPI: Sendable {
    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = ParsecEndpoints.live.api, session: URLSession? = nil) {
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            // Ephemeral, so no request or response touches the disk.
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.httpShouldSetCookies = false
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    /// Returns a session token. The password is used for this one request and never stored.
    public func signIn(email: String, password: String, code: String? = nil) async throws -> String {
        struct Credentials: Encodable {
            let email: String
            let password: String
            let tfa: String?
        }
        struct Response: Decodable {
            struct Nested: Decodable { let id: String? }
            let session_id: String?
            let data: Nested?
        }

        let code = code?.filter(\.isNumber)
        var request = URLRequest(url: baseURL.appending(path: "v1/auth"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Credentials(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            tfa: code?.isEmpty == false ? code : nil
        ))

        let (data, status) = try await perform(request)
        guard status == 200 || status == 201 else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            if status == 429 { throw APIError.rateLimited }
            if (code ?? "").isEmpty, failure?.asksForCode == true { throw APIError.needsTwoFactorCode }
            if (400..<500).contains(status) { throw APIError.rejected(failure?.error) }
            throw APIError.unexpectedResponse(status)
        }
        let response = try? JSONDecoder().decode(Response.self, from: data)
        guard let token = response?.session_id ?? response?.data?.id, !token.isEmpty else {
            throw APIError.unexpectedResponse(status)
        }
        return token
    }

    public func computers(token: String) async throws -> [Computer] {
        struct Response: Decodable {
            struct Host: Decodable {
                let peer_id: String
                let name: String?
                let user: Computer.Owner?
                let online: Bool?
                let players: Int?
            }
            let data: [Host]
        }

        let url = baseURL.appending(path: "v2/hosts").appending(queryItems: [
            URLQueryItem(name: "mode", value: "desktop"),
            URLQueryItem(name: "public", value: "false"),
        ])
        let response: Response = try await get(url, token: token)
        return response.data.map { host in
            let name = host.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Computer(
                id: host.peer_id,
                name: name.isEmpty ? "Unnamed PC" : name,
                owner: host.user,
                // The endpoint lists connectable machines, so a missing flag means online.
                isOnline: host.online ?? true,
                guestCount: host.players ?? 0
            )
        }
    }

    public func account(token: String) async throws -> Account {
        struct Response: Decodable { let data: Account }
        let response: Response = try await get(baseURL.appending(path: "me"), token: token)
        return response.data
    }

    // MARK: -

    private struct Failure: Decodable {
        struct Code: Decodable { let type: String? }
        let error: String?
        let codes: [Code]?
        let tfa_required: Bool?

        var asksForCode: Bool {
            if tfa_required == true { return true }
            let hints = (codes ?? []).compactMap(\.type) + [error ?? ""]
            return hints.contains { hint in
                let hint = hint.lowercased()
                return ["tfa", "2fa", "two-factor", "two factor"].contains { hint.contains($0) }
            }
        }
    }

    private func get<T: Decodable>(_ url: URL, token: String) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, status) = try await perform(request)
        switch status {
        case 200: break
        case 401, 403: throw APIError.sessionExpired
        case 429: throw APIError.rateLimited
        default: throw APIError.unexpectedResponse(status)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.unexpectedResponse(status)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw APIError.offline
        }
    }
}
