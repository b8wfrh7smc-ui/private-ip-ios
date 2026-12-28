import Foundation

/// Everything the tunnel extension needs, except the private key. The iPhone keeps this in its VPN settings.
public struct TunnelConfig: Codable, Equatable, Sendable {
    public struct Server: Codable, Equatable, Sendable {
        public let location: Location
        public let host: String
        public let port: Int
        public let publicKey: String
    }

    public let ipv4, ipv6: String
    /// The chosen server first, then others to move to if it stops answering.
    public let servers: [Server]
    public var killSwitch: Bool

    public static let dns = "10.66.0.1"
    public static let speedPort = 7000
    public static let delayPort = 51821

    public var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public init?(data: Data?) {
        guard let data, let config = try? JSONDecoder().decode(TunnelConfig.self, from: data), !config.servers.isEmpty else { return nil }
        self = config
    }
    init(ipv4: String, ipv6: String, servers: [Server], killSwitch: Bool) {
        (self.ipv4, self.ipv6, self.servers, self.killSwitch) = (ipv4, ipv6, servers, killSwitch)
    }
}

/// What the app and the tunnel extension say to each other.
public enum ProviderRequest: Codable, Sendable {
    case status
    case use(TunnelConfig)
    /// The extension measures while the VPN is on, because the app's own traffic goes through the tunnel.
    case delays([String: String])
}

public enum ProviderReply: Codable, Sendable {
    case on(Location, since: Date)
    case delays([String: Int])
    case failed
}

/// The iPhone's side of the VPN. In the app this is NetworkExtension.
public protocol VPNSystem: Sendable {
    func askPermission() async -> Bool
    /// Returns once the server has answered. Throws if it did not.
    func start(_ config: TunnelConfig, _ options: VPNOptions) async throws
    func stop(_ options: VPNOptions) async
    func apply(_ options: VPNOptions) async
    func remove() async
    func state() async -> TunnelState
    func states() -> AsyncStream<TunnelState>
    /// Milliseconds for each server that answered. Keys are server IDs, values are host names.
    func delays(_ hosts: [String: String]) async -> [String: Int]
    func speedMbps() async -> Double?
    func isMetered() async -> Bool
}

/// The real VPN: servers from the hub, the tunnel from the iPhone.
public actor HubTunnel: Tunnel {
    public nonisolated let isDemo = false
    private let account: DeviceAccount
    private let system: any VPNSystem
    private let cache: any SecretStore
    private var options = VPNOptions()
    private var fleet = Fleet()
    private var servers: [HubServer] = []

    public init(account: DeviceAccount, system: any VPNSystem, cache: any SecretStore) {
        self.account = account
        self.system = system
        self.cache = cache
        servers = cache.get("servers").flatMap { try? JSONDecoder().decode([HubServer].self, from: $0) } ?? []
    }

    public func askPermission() async -> Bool { await system.askPermission() }
    public func isMetered() async -> Bool { await system.isMetered() }
    public func measureSpeedMbps() async -> Double? { await system.speedMbps() }
    public func state() async -> TunnelState { await system.state() }
    public nonisolated func states() -> AsyncStream<TunnelState> { system.states() }
    public func disconnect() async { await system.stop(options) }
    public func remove() async { await system.remove() }

    public func use(_ options: VPNOptions) async {
        guard options != self.options else { return }
        self.options = options
        await system.apply(options)
    }

    public func measureServers() async -> Fleet {
        await loadServers()
        let delays = await system.delays(Dictionary(servers.map { ($0.id, $0.host) }, uniquingKeysWith: { a, _ in a }))
        var statuses: ServerStatuses = [:]
        for server in servers { statuses[server.id] = delays[server.id].map { ServerStatus(latencyMs: $0, load: server.load) } }
        fleet = Fleet(locations: servers.map(\.location), statuses: statuses)
        return fleet
    }

    /// If the hub is away, the last list still works.
    private func loadServers() async {
        guard let fresh = try? await account.api.servers() else { return }
        servers = fresh
        cache.set("servers", try? JSONEncoder().encode(fresh))
    }

    public func connect(to location: Location) async throws {
        do {
            let registration = try await account.registration()
            if !servers.contains(where: { $0.id == location.id }) { await loadServers() }
            do {
                try await start(location, registration)
            } catch let error as TunnelError where error == .unreachable {
                // Maybe this iPhone was removed from another device. Then add it again and try once more.
                guard try await account.repair() else { throw error }
                try await start(location, try await account.registration())
            }
        } catch let error as HubError {
            switch error {
            case .noPlan, .badPurchase: throw TunnelError.noPlan
            case .tooManyDevices(let list): throw TunnelError.tooManyDevices(list)
            default: throw TunnelError.unreachable
            }
        }
        try Task.checkCancellation()
    }

    private func start(_ location: Location, _ registration: Registration) async throws {
        guard let chosen = servers.first(where: { $0.id == location.id }) else { throw TunnelError.unreachable }
        let others = options.autoFix ? fleet.ranked.compactMap { l in servers.first { $0.id == l.id && l.id != location.id } } : []
        let list = ([chosen] + others.prefix(4)).map {
            TunnelConfig.Server(location: $0.location, host: $0.host, port: $0.port, publicKey: $0.publicKey)
        }
        try await system.start(TunnelConfig(ipv4: registration.ipv4, ipv6: registration.ipv6, servers: list, killSwitch: options.killSwitch), options)
    }
}

/// Reads WireGuard's own status text.
public enum WireGuardStatus {
    /// Seconds since the server last answered, or nil if it never did.
    public static func answerAge(_ text: String?, now: Date = Date()) -> TimeInterval? {
        let prefix = "last_handshake_time_sec="
        let times = (text ?? "").split(separator: "\n").compactMap { $0.hasPrefix(prefix) ? Double($0.dropFirst(prefix.count)) : nil }
        guard let last = times.max(), last > 0 else { return nil }
        return max(0, now.timeIntervalSince1970 - last)
    }

    /// WireGuard checks in at least every 2 minutes. After 200 seconds the server is gone.
    public static let lost: TimeInterval = 200
}
