import Foundation
import Security

struct APICredentials: Codable, Equatable, Sendable {
    enum Secret: Codable, Equatable, Sendable {
        case sessionCookie(String)
        case legacyToken(String)
    }

    let serverURL: URL
    let secret: Secret

    // Previous builds stored the raw token and kept its server in preferences.
    static func decode(_ data: Data, legacyServer: URL?) throws -> Self? {
        if let token = String(data: data, encoding: .utf8), token.hasPrefix("fitness_") {
            guard let legacyServer else { return nil }
            return Self(serverURL: legacyServer, secret: .legacyToken(token))
        }
        let credentials = try JSONDecoder().decode(Self.self, from: data)
        guard case .sessionCookie(let value) = credentials.secret, !value.isEmpty else { return nil }
        return credentials
    }
}

enum APICredentialsStorage {
    // The local journal belongs to one installation and owner, even while signed out.
    // These keys also let an existing token-only install upgrade without reconnecting.
    private static let userKey = "fitness.api.owner"
    private static let serverURLKey = "fitness.api.server-url"

    static var rememberedServer: URL? {
        UserDefaults.standard.string(forKey: serverURLKey).flatMap(APIConfiguration.normalizedServerURL)
    }

    static var rememberedUser: SessionUser? {
        guard let data = UserDefaults.standard.data(forKey: userKey) else { return nil }
        return try? JSONDecoder().decode(SessionUser.self, from: data)
    }

    static func remember(_ user: SessionUser) {
        UserDefaults.standard.set(try? JSONEncoder().encode(user), forKey: userKey)
    }

    static func load() throws -> APICredentials? {
        guard let data = try KeychainSession.load() else { return nil }
        return try APICredentials.decode(data, legacyServer: rememberedServer)
    }

    static func save(_ credentials: APICredentials) throws {
        // One atomic Keychain update binds the cookie to its original server.
        try KeychainSession.save(JSONEncoder().encode(credentials))
        UserDefaults.standard.set(credentials.serverURL.absoluteString, forKey: serverURLKey)
    }

    static func clear() throws {
        try KeychainSession.clear()
    }
}

private enum KeychainSession {
    private static let account = "api-token"
    private static let service = Bundle.main.bundleIdentifier ?? "com.jonton11.fitnessapp"

    static func load() throws -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne
            ] as CFDictionary,
            &item
        )

        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess,
              let data = item as? Data else {
            throw APICredentialsStorageError.keychain(status)
        }
        return data
    }

    static func save(_ data: Data) throws {
        let query = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ] as CFDictionary
        let attributes = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary
        let updateStatus = SecItemUpdate(query, attributes)

        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw APICredentialsStorageError.keychain(updateStatus)
        }

        let addStatus = SecItemAdd(
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ] as CFDictionary,
            nil
        )
        guard addStatus == errSecSuccess else {
            throw APICredentialsStorageError.keychain(addStatus)
        }
    }

    static func clear() throws {
        let status = SecItemDelete(
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account
            ] as CFDictionary
        )
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APICredentialsStorageError.keychain(status)
        }
    }
}

enum APICredentialsStorageError: Error {
    case keychain(OSStatus)
}
