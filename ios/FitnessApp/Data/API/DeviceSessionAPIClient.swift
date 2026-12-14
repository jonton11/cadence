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
    struct SignIn: Decodable, Sendable {
        let user: SessionUser
        let token: String
    }

    enum Failure: Error {
        case unauthorized, rateLimited, unavailable
    }

    private struct Profile: Decodable {
        let user: SessionUser
    }

    private let session: URLSession
    static let live = DeviceSessionAPIClient(session: URLSession(configuration: .ephemeral))

    init(session: URLSession) {
        self.session = session
    }

    func signIn(server: URL, email: String, password: String) async throws -> SignIn {
        var request = try APIConfiguration(baseURL: server).makeRequest(path: "/api/v1/device_session")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["session": ["email_address": email, "password": password]])
        let result = try JSONDecoder().decode(SignIn.self, from: await send(request))
        guard !result.token.isEmpty else { throw Failure.unavailable }
        return result
    }

    func profile(_ credentials: APICredentials) async throws -> SessionUser {
        let request = try APIConfiguration(baseURL: credentials.serverURL, bearerToken: credentials.token)
            .makeRequest(path: "/api/v1/session")
        return try JSONDecoder().decode(Profile.self, from: await send(request)).user
    }

    func revoke(_ credentials: APICredentials) async throws {
        var request = try APIConfiguration(baseURL: credentials.serverURL, bearerToken: credentials.token)
            .makeRequest(path: "/api/v1/device_session")
        request.httpMethod = "DELETE"
        do {
            _ = try await send(request)
        } catch Failure.unauthorized {
            // Already revoked, including a retry after a lost response.
        }
    }

    private func send(_ original: URLRequest) async throws -> Data {
        var request = original
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request, delegate: RejectRedirects())
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        switch http.statusCode {
        case 200..<300: return data
        case 401: throw Failure.unauthorized
        case 429: throw Failure.rateLimited
        default: throw Failure.unavailable
        }
    }
}

// A redirect must never forward a password or bearer credential to another origin.
private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
