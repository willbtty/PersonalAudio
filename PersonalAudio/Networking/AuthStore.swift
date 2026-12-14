import Foundation
import Security

nonisolated struct AuthTokens: Codable, Equatable, Sendable {
    /// JWT access token (2.26+) or the legacy API token on older servers.
    var accessToken: String
    /// Present on 2.26+ servers; used with `POST /auth/refresh`.
    var refreshToken: String?

    var canRefresh: Bool { refreshToken != nil }

    init(accessToken: String, refreshToken: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }

    /// Picks the right token from a login/refresh response, falling back to the legacy token.
    init?(user: ABSUser) {
        if let access = user.accessToken, !access.isEmpty {
            self.init(accessToken: access, refreshToken: user.refreshToken)
        } else if let legacy = user.token, !legacy.isEmpty {
            self.init(accessToken: legacy, refreshToken: nil)
        } else {
            return nil
        }
    }
}

nonisolated protocol TokenStorage: Sendable {
    func load() -> AuthTokens?
    func save(_ tokens: AuthTokens?)
}

/// Stores tokens in the Keychain. `AfterFirstUnlock` lets background playback keep syncing
/// progress (and refreshing tokens) while the phone is locked.
nonisolated struct KeychainTokenStorage: TokenStorage {
    var service = "com.personalaudio.app.auth"
    var account = "tokens"

    func load() -> AuthTokens? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AuthTokens.self, from: data)
    }

    func save(_ tokens: AuthTokens?) {
        SecItemDelete(baseQuery() as CFDictionary)
        guard let tokens, let data = try? JSONEncoder().encode(tokens) else { return }
        var attributes = baseQuery()
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// For tests and previews.
nonisolated final class InMemoryTokenStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: AuthTokens?

    init(tokens: AuthTokens? = nil) {
        self.tokens = tokens
    }

    func load() -> AuthTokens? {
        lock.withLock { tokens }
    }

    func save(_ tokens: AuthTokens?) {
        lock.withLock { self.tokens = tokens }
    }
}
