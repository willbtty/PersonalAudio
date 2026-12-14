import Foundation
import Network
import Observation

nonisolated enum ProbeResult: Sendable, Equatable {
    case reachable(serverVersion: String?)
    case unreachable(reason: String)

    var isReachable: Bool {
        if case .reachable = self { return true }
        return false
    }
}

/// Checks whether an address answers as an Audiobookshelf server.
nonisolated protocol ServerProbing: Sendable {
    func probe(_ baseURL: URL) async -> ProbeResult
}

/// Probes `GET {base}/status` (unauthenticated). Besides reachability this confirms the host is
/// really Audiobookshelf, so a captive portal or a different service on the same IP never wins.
nonisolated struct HTTPServerProbe: ServerProbing {
    var timeout: TimeInterval = 4

    func probe(_ baseURL: URL) async -> ProbeResult {
        var request = URLRequest(url: baseURL.appendingAPIPath("status"))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 1
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable(reason: "Invalid response")
            }
            guard http.statusCode == 200 else {
                return .unreachable(reason: "HTTP \(http.statusCode)")
            }
            guard let status = try? JSONDecoder().decode(ServerStatus.self, from: data),
                  status.app == "audiobookshelf" || status.isInit != nil || status.serverVersion != nil else {
                return .unreachable(reason: "Not an Audiobookshelf server")
            }
            return .reachable(serverVersion: status.serverVersion)
        } catch {
            return .unreachable(reason: Self.describe(error))
        }
    }

    static func describe(_ error: any Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut: return "Timed out"
        case .cannotFindHost, .dnsLookupFailed: return "Host not found"
        case .cannotConnectToHost: return "Connection refused"
        case .notConnectedToInternet: return "No network connection"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "TLS/certificate error"
        case .appTransportSecurityRequiresSecureConnection: return "Insecure connection blocked"
        case .cancelled: return "Cancelled"
        default: return urlError.localizedDescription
        }
    }
}

/// Live status of each configured address, shown in onboarding and Settings.
nonisolated enum AddressStatus: Sendable, Equatable {
    case unknown
    case checking
    case reachable(serverVersion: String?)
    case unreachable(reason: String)

    init(_ result: ProbeResult) {
        switch result {
        case .reachable(let version): self = .reachable(serverVersion: version)
        case .unreachable(let reason): self = .unreachable(reason: reason)
        }
    }
}

/// Decides which of the configured server addresses to talk to, and keeps re-deciding as the
/// network changes. This is what makes the backup (e.g. Tailscale) URL transparent:
///
/// * all addresses are probed concurrently; the highest-priority one that answers wins
/// * if a lower-priority address answers first, higher-priority ones get a short grace period
///   (so a dead LAN IP never costs a full timeout)
/// * re-resolves on launch/foreground, on network path changes (Wi-Fi ↔ cellular, VPN up/down)
///   and whenever a request fails with a connectivity error
/// * while on a backup address, periodically checks whether the primary is back (fail-back)
@Observable
final class ConnectionManager {
    enum State: Equatable {
        case idle
        case resolving
        case connected(ServerAddress)
        case offline
    }

    private(set) var state: State = .idle
    private(set) var addressStatuses: [UUID: AddressStatus] = [:]
    private(set) var serverVersion: String?
    private(set) var lastResolvedAt: Date?
    /// When the last resolution finished (successfully or not).
    @ObservationIgnored private(set) var lastResolveAttempt: Date?

    var configuration: ServerConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            store?.save(configuration)
            addressStatuses = [:]
            if case .connected(let address) = state, configuration.addresses.contains(address) == false {
                state = configuration.isEmpty ? .idle : .resolving
            }
            if configuration.isEmpty { state = .idle }
        }
    }

    var activeAddress: ServerAddress? {
        if case .connected(let address) = state { return address }
        return nil
    }

    var activeBaseURL: URL? { activeAddress?.url }

    var isUsingBackup: Bool {
        guard let active = activeAddress, let primary = configuration.primary else { return false }
        return active.id != primary.id
    }

    var isOffline: Bool { state == .offline }

    /// True right after a failed resolution, so a burst of requests (e.g. a screen of cover
    /// images) fails fast instead of each re-probing every address.
    var recentlyFoundOffline: Bool {
        guard state == .offline, let lastResolveAttempt else { return false }
        return Date().timeIntervalSince(lastResolveAttempt) < 8
    }

    /// Called whenever the active base URL changes (e.g. the player rebuilds stream URLs).
    @ObservationIgnored var onActiveAddressChange: ((ServerAddress?) -> Void)?

    private let probe: any ServerProbing
    private let store: ServerConfigurationStore?
    private let primaryGracePeriod: Duration
    private let failBackInterval: Duration
    @ObservationIgnored private var resolveTask: Task<ServerAddress?, Never>?
    @ObservationIgnored private var failBackTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastPathSignature: String?
    @ObservationIgnored private var pathDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var isAppActive = true

    init(
        configuration: ServerConfiguration,
        probe: any ServerProbing = HTTPServerProbe(),
        store: ServerConfigurationStore? = ServerConfigurationStore(),
        primaryGracePeriod: Duration = .milliseconds(1500),
        failBackInterval: Duration = .seconds(60)
    ) {
        self.configuration = configuration
        self.probe = probe
        self.store = store
        self.primaryGracePeriod = primaryGracePeriod
        self.failBackInterval = failBackInterval
    }

    // MARK: Resolution

    /// Picks the best reachable address. Concurrent callers share one resolution.
    @discardableResult
    func resolve() async -> ServerAddress? {
        if let resolveTask {
            return await resolveTask.value
        }
        let task = Task { await self.performResolve() }
        resolveTask = task
        let result = await task.value
        resolveTask = nil
        return result
    }

    /// Called by the API client / player when a request to `baseURL` failed with a
    /// connectivity error. Returns the address to retry on, if any.
    @discardableResult
    func reportFailure(baseURL: URL) async -> ServerAddress? {
        if let resolveTask {
            return await resolveTask.value
        }
        if let active = activeAddress, active.url != baseURL {
            // Someone already moved us to a different address.
            return active
        }
        return await resolve()
    }

    /// Probes every address to completion (no grace shortcut) so the UI can show the status of
    /// each one, then applies the normal priority choice.
    @discardableResult
    func checkAllAddresses() async -> ServerAddress? {
        let addresses = configuration.addresses
        guard !addresses.isEmpty else {
            setState(.idle)
            return nil
        }
        for address in addresses {
            addressStatuses[address.id] = .checking
        }
        let probe = self.probe
        let results = await withTaskGroup(of: (Int, ProbeResult).self) { group in
            for (index, address) in addresses.enumerated() {
                let url = address.url
                group.addTask { (index, await probe.probe(url)) }
            }
            var collected: [Int: ProbeResult] = [:]
            for await (index, result) in group {
                collected[index] = result
            }
            return collected
        }
        for (index, result) in results {
            addressStatuses[addresses[index].id] = AddressStatus(result)
        }
        lastResolveAttempt = Date()
        let chosen = addresses.indices.first { results[$0]?.isReachable == true }
        if let chosen, case .reachable(let version) = results[chosen] {
            apply(address: addresses[chosen], version: version)
            return addresses[chosen]
        }
        setState(.offline)
        return nil
    }

    private func performResolve() async -> ServerAddress? {
        let addresses = configuration.addresses
        guard !addresses.isEmpty else {
            setState(.idle)
            return nil
        }
        if activeAddress == nil {
            setState(.resolving)
        }
        let selection = await Self.selectAddress(
            from: addresses,
            probe: probe,
            gracePeriod: primaryGracePeriod
        ) { [weak self] index, result in
            guard let self, addresses.indices.contains(index) else { return }
            self.addressStatuses[addresses[index].id] = AddressStatus(result)
        }
        // Configuration changed while probing: start over with the new one.
        guard addresses == configuration.addresses else {
            return await performResolve()
        }
        lastResolveAttempt = Date()
        if let selection {
            apply(address: addresses[selection.index], version: selection.serverVersion)
            return addresses[selection.index]
        }
        setState(.offline)
        return nil
    }

    private func apply(address: ServerAddress, version: String?) {
        if let version { serverVersion = version }
        lastResolvedAt = Date()
        setState(.connected(address))
    }

    private func setState(_ newState: State) {
        let previousAddress = activeAddress
        state = newState
        if previousAddress != activeAddress {
            onActiveAddressChange?(activeAddress)
        }
        updateFailBackLoop()
    }

    nonisolated struct Selection: Equatable, Sendable {
        var index: Int
        var serverVersion: String?
    }

    private nonisolated enum ProbeEvent: Sendable {
        case result(Int, ProbeResult)
        case graceExpired
    }

    /// Pure selection logic (unit-tested): probe all addresses concurrently and return the
    /// highest-priority reachable one, waiting at most `gracePeriod` for higher-priority
    /// addresses once a lower-priority one has answered.
    static func selectAddress(
        from addresses: [ServerAddress],
        probe: any ServerProbing,
        gracePeriod: Duration,
        onResult: (Int, ProbeResult) -> Void = { _, _ in }
    ) async -> Selection? {
        guard !addresses.isEmpty else { return nil }
        let urls = addresses.map(\.url)

        return await withTaskGroup(of: ProbeEvent.self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask { .result(index, await probe.probe(url)) }
            }

            var results: [Int: ProbeResult] = [:]
            var graceStarted = false

            func bestDecided() -> Selection? {
                // Highest-priority success where every higher-priority address already failed.
                for index in urls.indices {
                    guard let result = results[index] else { return nil }
                    if case .reachable(let version) = result {
                        return Selection(index: index, serverVersion: version)
                    }
                }
                return nil
            }

            func bestAvailable() -> Selection? {
                for index in urls.indices {
                    if case .reachable(let version)? = results[index] {
                        return Selection(index: index, serverVersion: version)
                    }
                }
                return nil
            }

            while let event = await group.next() {
                switch event {
                case .result(let index, let result):
                    results[index] = result
                    onResult(index, result)
                    if let decided = bestDecided() {
                        group.cancelAll()
                        return decided
                    }
                    if !graceStarted, bestAvailable() != nil {
                        graceStarted = true
                        group.addTask {
                            try? await Task.sleep(for: gracePeriod)
                            return .graceExpired
                        }
                    }
                    if results.count == urls.count {
                        group.cancelAll()
                        return bestAvailable()
                    }
                case .graceExpired:
                    if let available = bestAvailable() {
                        group.cancelAll()
                        return available
                    }
                }
            }
            return bestAvailable()
        }
    }

    // MARK: Fail-back to the primary

    private func updateFailBackLoop() {
        let shouldRun = isUsingBackup && isAppActive
        if shouldRun, failBackTask == nil {
            let interval = failBackInterval
            failBackTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled, let self else { return }
                    await self.checkPrimaryForFailBack()
                }
            }
        } else if !shouldRun {
            failBackTask?.cancel()
            failBackTask = nil
        }
    }

    func checkPrimaryForFailBack() async {
        guard isUsingBackup, let primary = configuration.primary, resolveTask == nil else { return }
        let result = await probe.probe(primary.url)
        addressStatuses[primary.id] = AddressStatus(result)
        if case .reachable(let version) = result, isUsingBackup {
            apply(address: primary, version: version)
        }
    }

    // MARK: App lifecycle & network changes

    func setAppActive(_ active: Bool) {
        isAppActive = active
        updateFailBackLoop()
        if active, !configuration.isEmpty {
            Task { await self.resolve() }
        }
    }

    func startMonitoringNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let signature = Self.signature(of: path)
            Task { @MainActor [weak self] in
                self?.networkPathChanged(signature: signature)
            }
        }
        monitor.start(queue: DispatchQueue(label: "PersonalAudio.NetworkMonitor"))
        pathMonitor = monitor
    }

    func stopMonitoringNetwork() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private nonisolated static func signature(of path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
        return "\(path.status == .satisfied)|\(interfaces)"
    }

    private func networkPathChanged(signature: String) {
        defer { lastPathSignature = signature }
        guard let previous = lastPathSignature, previous != signature, !configuration.isEmpty else { return }
        // Debounce: interfaces (especially VPN tunnels) tend to flap for a moment.
        pathDebounceTask?.cancel()
        pathDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            await self.resolve()
        }
    }
}
