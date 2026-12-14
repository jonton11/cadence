import Foundation

struct APIConfiguration: Sendable {
    private let loadCredentials: @Sendable () -> APICredentials?

    static let live = APIConfiguration {
        try? APICredentialsStorage.load()
    }

    init(
        baseURL: URL,
        bearerToken: String? = nil
    ) {
        let credentials = APICredentials(
            serverURL: baseURL,
            token: bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
        loadCredentials = { credentials }
    }

    init(loadCredentials: @escaping @Sendable () -> APICredentials?) {
        self.loadCredentials = loadCredentials
    }

    func makeRequest(
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        guard let credentials = loadCredentials() else { throw APIConfigurationError.signedOut }
        let baseURL = credentials.serverURL
        guard Self.isAllowedServerURL(baseURL) else {
            throw APIConfigurationError.insecureServerURL
        }

        let url = baseURL.appending(path: path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw APIConfigurationError.invalidURL
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems

        guard let requestURL = components.url else {
            throw APIConfigurationError.invalidURL
        }

        var request = URLRequest(url: requestURL)
        if !credentials.token.isEmpty {
            request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        }
        request.httpShouldHandleCookies = false
        return request
    }

    static func normalizedServerURL(from value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            return nil
        }

        components.scheme = scheme
        components.host = host
        components.path = components.path == "/" ? "" : components.path

        guard let url = components.url, isAllowedServerURL(url) else {
            return nil
        }
        return url
    }

    private static func isAllowedServerURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            return false
        }

        return scheme == "https" || (
            scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        )
    }
}

enum APIConfigurationError: Error, Equatable {
    case signedOut
    case invalidURL
    case insecureServerURL
}
