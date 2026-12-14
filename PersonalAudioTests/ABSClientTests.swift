import Foundation
import Testing
@testable import PersonalAudio

/// Serialized because MockURLProtocol's handler is shared static state.
@Suite(.serialized) struct ABSClientTests {
    nonisolated static let userJSON = #"{"id":"usr_1","username":"will","type":"user","mediaProgress":[],"bookmarks":[]}"#

    private func makeClient(tokens: AuthTokens?, probe: FakeProbe) -> ABSClient {
        let manager = ConnectionManager(configuration: Fixtures.configuration, probe: probe, store: nil, primaryGracePeriod: .milliseconds(100))
        return ABSClient(connection: manager, storage: InMemoryTokenStorage(tokens: tokens), session: MockURLProtocol.makeSession())
    }

    @Test func refreshesExpiredTokenOnceAndRetries() async throws {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        let counter = Counter()
        MockURLProtocol.handler = { request in
            let path = request.url?.path() ?? ""
            if path.hasSuffix("/auth/refresh") {
                counter.increment("refresh")
                #expect(request.value(forHTTPHeaderField: "x-refresh-token") == "refresh-1")
                Thread.sleep(forTimeInterval: 0.2)
                let body = #"{"user":{"id":"usr_1","username":"will","accessToken":"access-2","refreshToken":"refresh-2"}}"#
                return (200, Data(body.utf8))
            }
            if path.hasSuffix("/api/me") {
                counter.increment("me")
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer access-2" {
                    return (200, Data(Self.userJSON.utf8))
                }
                return (401, Data("Unauthorized".utf8))
            }
            return (404, Data())
        }
        defer { MockURLProtocol.handler = nil }

        let client = makeClient(tokens: AuthTokens(accessToken: "access-1", refreshToken: "refresh-1"), probe: probe)
        async let first = client.send(API.me())
        async let second = client.send(API.me())
        let (a, b) = try await (first, second)

        #expect(a.username == "will")
        #expect(b.username == "will")
        #expect(counter.value("refresh") == 1)
        #expect(client.tokens == AuthTokens(accessToken: "access-2", refreshToken: "refresh-2"))
    }

    @Test func signsOutWhenRefreshIsRejected() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        MockURLProtocol.handler = { _ in (401, Data("Unauthorized".utf8)) }
        defer { MockURLProtocol.handler = nil }

        let client = makeClient(tokens: AuthTokens(accessToken: "a", refreshToken: "r"), probe: probe)
        var lost = false
        client.onAuthenticationLost = { lost = true }
        await #expect(throws: ABSError.unauthorized) {
            _ = try await client.send(API.me())
        }
        #expect(lost)
        #expect(client.tokens == nil)
    }

    @Test func retriesOnBackupAfterConnectivityFailure() async throws {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        probe.set("100.64.0.5", reachable: true)
        MockURLProtocol.handler = { request in
            if request.url?.host() == "abs.example.com" {
                throw URLError(.cannotConnectToHost)
            }
            return (200, Data(Self.userJSON.utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let client = makeClient(tokens: AuthTokens(accessToken: "a", refreshToken: nil), probe: probe)
        #expect(await client.connection.resolve() == Fixtures.primary)

        // The primary stops answering (e.g. we left home Wi-Fi).
        probe.set("abs.example.com", reachable: false)
        let user = try await client.send(API.me())
        #expect(user.username == "will")
        #expect(client.connection.activeAddress == Fixtures.backup)
    }

    @Test func loginStoresJWTTokensAndFallsBackToLegacyToken() async throws {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        MockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "x-return-tokens") == "true")
            let body = #"{"user":{"id":"usr_1","username":"will","token":"legacy-token"},"userDefaultLibraryId":"lib_1","serverSettings":{"version":"2.20.0"}}"#
            return (200, Data(body.utf8))
        }
        defer { MockURLProtocol.handler = nil }

        let client = makeClient(tokens: nil, probe: probe)
        let response = try await client.login(username: "will", password: "secret")
        #expect(response.userDefaultLibraryId == "lib_1")
        #expect(client.tokens == AuthTokens(accessToken: "legacy-token", refreshToken: nil))
    }

    @Test func badPasswordIsReportedClearly() async {
        let probe = FakeProbe()
        probe.set("abs.example.com", reachable: true)
        MockURLProtocol.handler = { _ in (401, Data("Unauthorized".utf8)) }
        defer { MockURLProtocol.handler = nil }

        let client = makeClient(tokens: nil, probe: probe)
        await #expect(throws: ABSError.invalidCredentials) {
            _ = try await client.login(username: "will", password: "wrong")
        }
    }
}
