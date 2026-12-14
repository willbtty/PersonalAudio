import Foundation
@testable import PersonalAudio

/// A probe whose answers (and delays) can be changed during a test.
nonisolated final class FakeProbe: ServerProbing, @unchecked Sendable {
    nonisolated struct Behavior {
        var delay: Duration
        var result: ProbeResult
    }

    private let lock = NSLock()
    private var behaviors: [String: Behavior] = [:]
    private var calls: [String] = []

    func set(_ host: String, reachable: Bool, delay: Duration = .zero, version: String = "2.39.0") {
        lock.withLock {
            behaviors[host] = Behavior(
                delay: delay,
                result: reachable ? .reachable(serverVersion: version) : .unreachable(reason: "down")
            )
        }
    }

    var callCount: Int { lock.withLock { calls.count } }

    func probe(_ baseURL: URL) async -> ProbeResult {
        let host = baseURL.host() ?? ""
        let behavior = lock.withLock { () -> Behavior? in
            calls.append(host)
            return behaviors[host]
        }
        guard let behavior else { return .unreachable(reason: "unknown host") }
        if behavior.delay > .zero {
            do {
                try await Task.sleep(for: behavior.delay)
            } catch {
                return .unreachable(reason: "cancelled")
            }
        }
        return behavior.result
    }
}

enum Fixtures {
    static let primary = ServerAddress(url: URL(string: "https://abs.example.com")!, label: "Home")
    static let backup = ServerAddress(url: URL(string: "http://100.64.0.5:13378")!, label: "Tailscale")
    static let configuration = ServerConfiguration(addresses: [primary, backup])
}

/// Intercepts URLSession traffic for ABSClient tests.
nonisolated final class MockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    nonisolated(unsafe) static var handler: Handler?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(_ key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
    }

    func value(_ key: String) -> Int {
        lock.withLock { counts[key, default: 0] }
    }
}
