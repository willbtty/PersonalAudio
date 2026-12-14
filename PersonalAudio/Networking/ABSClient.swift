import Foundation
import Observation

nonisolated enum ABSError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case offline
    case unauthorized
    case invalidCredentials
    case http(status: Int, message: String?)
    case decoding(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No server is configured."
        case .offline: "Can't reach your server on any of its addresses."
        case .unauthorized: "Your session expired. Please sign in again."
        case .invalidCredentials: "Incorrect username or password."
        case .http(let status, let message):
            if let message, !message.isEmpty, message.count < 200 { "Server error \(status): \(message)" } else { "Server error \(status)." }
        case .decoding(let detail): "Unexpected response from server (\(detail))."
        case .invalidResponse: "Invalid response from server."
        }
    }
}

nonisolated extension URLError {
    /// Errors that mean "this address isn't reachable right now" (as opposed to a server error),
    /// i.e. the cases where trying another address can help.
    var isConnectivityFailure: Bool {
        switch code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut,
             .networkConnectionLost, .notConnectedToInternet, .secureConnectionFailed,
             .cannotLoadFromNetwork, .internationalRoamingOff, .dataNotAllowed,
             .callIsActive, .resourceUnavailable:
            true
        default:
            false
        }
    }
}

/// async/await client for the Audiobookshelf API.
///
/// Every request is built against `ConnectionManager.activeBaseURL`. If it fails with a
/// connectivity error the connection manager re-resolves (e.g. switches to the Tailscale
/// address) and the request is retried once. A 401 triggers a single shared token refresh and
/// one retry.
@Observable
final class ABSClient {
    let connection: ConnectionManager
    private(set) var tokens: AuthTokens?

    /// Invoked when the server rejects our credentials and they can't be refreshed.
    @ObservationIgnored var onAuthenticationLost: (() -> Void)?

    @ObservationIgnored private let storage: any TokenStorage
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var refreshTask: Task<AuthTokens, any Error>?

    init(connection: ConnectionManager, storage: any TokenStorage = KeychainTokenStorage(), session: URLSession? = nil) {
        self.connection = connection
        self.storage = storage
        self.tokens = storage.load()
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 20
            configuration.waitsForConnectivity = false
            configuration.httpMaximumConnectionsPerHost = 6
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration)
        }
    }

    var isAuthenticated: Bool { tokens != nil }

    func setTokens(_ newTokens: AuthTokens?) {
        tokens = newTokens
        storage.save(newTokens)
    }

    // MARK: Requests

    func send<Response>(_ endpoint: Endpoint<Response>) async throws -> Response {
        let data = try await perform(endpoint, allowRefresh: true, allowFailover: true)
        if Response.self == EmptyResponse.self, let empty = EmptyResponse() as? Response {
            return empty
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw ABSError.decoding(Self.describe(decodingError: error))
        }
    }

    /// Raw bytes for an authenticated GET (cover art, author images).
    func data(path: String, query: [URLQueryItem] = []) async throws -> Data {
        let endpoint = Endpoint<EmptyResponse>(path: path, query: query, timeout: 30)
        return try await perform(endpoint, allowRefresh: true, allowFailover: true)
    }

    /// An authorized request for an absolute URL on the active server (used for downloads).
    func authorizedRequest(path: String) async throws -> URLRequest {
        guard let base = try await currentBaseURL() else { throw ABSError.offline }
        var request = URLRequest(url: base.appendingAPIPath(path))
        if let tokens {
            request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func currentBaseURL() async throws -> URL? {
        if connection.configuration.isEmpty { throw ABSError.notConfigured }
        if let base = connection.activeBaseURL { return base }
        if connection.recentlyFoundOffline { throw ABSError.offline }
        return await connection.resolve()?.url
    }

    private func perform<Response>(
        _ endpoint: Endpoint<Response>,
        allowRefresh: Bool,
        allowFailover: Bool
    ) async throws -> Data {
        guard let baseURL = try await currentBaseURL() else { throw ABSError.offline }
        let request = endpoint.makeRequest(baseURL: baseURL, accessToken: tokens?.accessToken)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.isConnectivityFailure {
            guard allowFailover else { throw ABSError.offline }
            guard await connection.reportFailure(baseURL: baseURL) != nil else { throw ABSError.offline }
            return try await perform(endpoint, allowRefresh: allowRefresh, allowFailover: false)
        }

        guard let http = response as? HTTPURLResponse else { throw ABSError.invalidResponse }

        if http.statusCode == 401, endpoint.requiresAuth {
            if allowRefresh, tokens?.canRefresh == true {
                try await refreshTokens()
                return try await perform(endpoint, allowRefresh: false, allowFailover: allowFailover)
            }
            authenticationLost()
            throw ABSError.unauthorized
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data.prefix(300), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ABSError.http(status: http.statusCode, message: message)
        }
        return data
    }

    // MARK: Auth

    func login(username: String, password: String) async throws -> LoginResponse {
        let response: LoginResponse
        do {
            response = try await send(API.login(username: username, password: password))
        } catch ABSError.http(let status, _) where status == 401 || status == 403 {
            throw ABSError.invalidCredentials
        }
        guard let newTokens = AuthTokens(user: response.user) else {
            throw ABSError.decoding("login response had no token")
        }
        setTokens(newTokens)
        return response
    }

    func logout() async {
        let refresh = tokens?.refreshToken
        _ = try? await send(API.logout(refreshToken: refresh))
        setTokens(nil)
    }

    /// Single-flight refresh: concurrent 401s share one `/auth/refresh` call, and the new
    /// tokens are stored before any waiter resumes.
    func refreshTokens() async throws {
        if let refreshTask {
            _ = try await refreshTask.value
            return
        }
        guard let refreshToken = tokens?.refreshToken else {
            authenticationLost()
            throw ABSError.unauthorized
        }
        let task = Task { () async throws -> AuthTokens in
            let response = try await self.send(API.refresh(refreshToken: refreshToken))
            guard var newTokens = AuthTokens(user: response.user) else {
                throw ABSError.unauthorized
            }
            if newTokens.refreshToken == nil {
                newTokens.refreshToken = refreshToken
            }
            self.setTokens(newTokens)
            return newTokens
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            _ = try await task.value
        } catch let error as ABSError {
            if case .http(let status, _) = error, status == 401 || status == 403 {
                authenticationLost()
                throw ABSError.unauthorized
            }
            throw error
        }
    }

    private func authenticationLost() {
        guard tokens != nil else { return }
        setTokens(nil)
        onAuthenticationLost?()
    }

    private static func describe(decodingError error: any Error) -> String {
        guard let decodingError = error as? DecodingError else { return error.localizedDescription }
        switch decodingError {
        case .keyNotFound(let key, let context):
            return "missing \(key.stringValue) at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return "\(context.debugDescription) at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        @unknown default:
            return decodingError.localizedDescription
        }
    }
}
