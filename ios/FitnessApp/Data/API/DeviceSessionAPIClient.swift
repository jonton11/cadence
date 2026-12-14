import Foundation

struct SessionUser: Codable, Equatable, Sendable {
    let id: UUID
    let emailAddress: String

    enum CodingKeys: String, CodingKey {
        case id
        case emailAddress = "email_address"
    }
}

struct DeviceSessionAPIClient: Sendable {
    struct SignIn: Sendable {
        let user: SessionUser
        let credentials: APICredentials
    }

    enum Failure: Error {
        case unauthorized, rateLimited, unavailable
    }

    private struct Profile: Decodable {
        let user: SessionUser
    }

    private let session: URLSession
    static let live = DeviceSessionAPIClient(session: .fitness)

    init(session: URLSession) {
        self.session = session
    }

    func signIn(server: URL, email: String, password: String) async throws -> SignIn {
        var request = try APIConfiguration(baseURL: server).makeRequest(path: "/api/v1/session")
        request.httpBody = try JSONEncoder().encode(["session": ["email_address": email, "password": password]])
        return try await createSession(request, server: server)
    }

    func exchange(_ credentials: APICredentials) async throws -> SignIn {
        let request = try APIConfiguration { credentials }.makeRequest(path: "/api/v1/session")
        return try await createSession(request, server: credentials.serverURL)
    }

    private func createSession(_ original: URLRequest, server: URL) async throws -> SignIn {
        var request = original
        request.httpMethod = "POST"
        let (data, response) = try await send(request)
        guard let url = request.url, response.url == url,
              let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url)
                .first(where: { $0.name == APIConfiguration.cookieName }),
              cookie.isHTTPOnly, !cookie.value.isEmpty else { throw Failure.unavailable }

        return SignIn(
            user: try JSONDecoder().decode(Profile.self, from: data).user,
            credentials: APICredentials(serverURL: server, secret: .sessionCookie(cookie.value))
        )
    }

    func profile(_ credentials: APICredentials) async throws -> SessionUser {
        let request = try APIConfiguration { credentials }.makeRequest(path: "/api/v1/session")
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(Profile.self, from: data).user
    }

    func revoke(_ credentials: APICredentials) async throws {
        let path: String
        switch credentials.secret {
        case .sessionCookie: path = "/api/v1/session"
        case .legacyToken: path = "/api/v1/device_session"
        }
        var request = try APIConfiguration { credentials }.makeRequest(path: path)
        request.httpMethod = "DELETE"
        do {
            _ = try await send(request)
        } catch Failure.unauthorized {
            // Already revoked, including a retry after a lost response.
        }
    }

    private func send(_ original: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = original
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        switch http.statusCode {
        case 200..<300: return (data, http)
        case 401: throw Failure.unauthorized
        case 429: throw Failure.rateLimited
        default: throw Failure.unavailable
        }
    }
}
