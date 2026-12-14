import Foundation

/// One way of reaching the Audiobookshelf server, e.g. the home LAN/public URL or a Tailscale IP.
nonisolated struct ServerAddress: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var url: URL
    var label: String

    init(id: UUID = UUID(), url: URL, label: String) {
        self.id = id
        self.url = url
        self.label = label
    }
}

/// The ordered list of addresses for a single server. Index 0 is the primary address,
/// index 1 the backup. The connection manager always prefers the lowest index that answers.
nonisolated struct ServerConfiguration: Codable, Hashable, Sendable {
    var addresses: [ServerAddress]

    var primary: ServerAddress? { addresses.first }
    var backup: ServerAddress? { addresses.count > 1 ? addresses[1] : nil }
    var isEmpty: Bool { addresses.isEmpty }

    func priority(of address: ServerAddress) -> Int? {
        addresses.firstIndex { $0.id == address.id }
    }

    static let empty = ServerConfiguration(addresses: [])
}

/// Persists the server configuration (no secrets) in UserDefaults.
nonisolated struct ServerConfigurationStore: Sendable {
    private let key = "serverConfiguration.v1"

    func load() -> ServerConfiguration {
        guard let data = UserDefaults.standard.data(forKey: key),
              let config = try? JSONDecoder().decode(ServerConfiguration.self, from: data) else {
            return .empty
        }
        return config
    }

    func save(_ configuration: ServerConfiguration) {
        if let data = try? JSONEncoder().encode(configuration) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// Turns whatever the user typed ("192.168.1.10:13378", "abs.example.com/", "http://100.64.0.5:13378")
/// into a clean base URL with a scheme and no trailing slash. Sub-paths (reverse proxies) are kept.
nonisolated enum URLNormalizer {
    static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }

        if !text.contains("://") {
            let hostAndPort = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
            let host = hostAndPort.split(separator: ":").first.map(String.init) ?? hostAndPort
            text = (prefersPlainHTTP(host: host) ? "http://" : "https://") + text
        }

        while text.hasSuffix("/") {
            text.removeLast()
        }

        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    /// IP addresses, `.local` names and single-label hosts are almost always plain HTTP on a
    /// home network or tailnet; everything else is assumed to sit behind TLS.
    static func prefersPlainHTTP(host: String) -> Bool {
        let lower = host.lowercased()
        if isIPv4(lower) { return true }
        if lower == "localhost" || lower.hasSuffix(".local") { return true }
        if !lower.contains(".") { return true }
        return false
    }

    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, let value = Int(part) else { return false }
            return (0...255).contains(value)
        }
    }

    /// A short human-readable form for UI, e.g. "100.64.0.5:13378".
    static func displayString(for url: URL) -> String {
        var text = url.absoluteString
        if let range = text.range(of: "://") {
            text = String(text[range.upperBound...])
        }
        return text
    }
}

nonisolated extension URL {
    /// Appends an API path ("api/libraries" or "/api/libraries") to a base URL that may itself
    /// contain a sub-path (e.g. https://host/audiobookshelf).
    func appendingAPIPath(_ path: String) -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return appending(path: trimmed)
    }
}

/// Suggests friendly names for addresses ("Tailscale", "Home Network").
nonisolated enum AddressLabeler {
    static func suggestedLabel(for url: URL, isPrimary: Bool) -> String {
        let host = (url.host() ?? "").lowercased()
        if host.hasSuffix(".ts.net") || isTailscaleIP(host) { return "Tailscale" }
        if isPrivateIP(host) || host.hasSuffix(".local") || !host.contains(".") { return "Home Network" }
        return isPrimary ? "Primary" : "Backup"
    }

    /// Tailscale hands out addresses from the 100.64.0.0/10 CGNAT range.
    static func isTailscaleIP(_ host: String) -> Bool {
        guard let octets = ipv4Octets(host) else { return false }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    static func isPrivateIP(_ host: String) -> Bool {
        guard let octets = ipv4Octets(host) else { return false }
        switch (octets[0], octets[1]) {
        case (10, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (127, _): return true
        default: return false
        }
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        guard URLNormalizer.isIPv4(host) else { return nil }
        return host.split(separator: ".").compactMap { Int($0) }
    }
}
