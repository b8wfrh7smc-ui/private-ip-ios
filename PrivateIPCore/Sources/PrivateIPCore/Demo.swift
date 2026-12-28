import Foundation

/// Stands in for the real tunnel until there are servers. It protects nothing, and says so with `isDemo`.
public actor DemoTunnel: Tunnel {
    public nonisolated let isDemo = true
    private let delay: Duration
    private(set) var current: Location?
    private var speed: [Location.ID: Double] = ["us-nyc": 240, "us-lax": 268, "eu-lon": 182, "eu-ams": 176, "eu-fra": 171]

    public init(delay: Duration = .milliseconds(700)) { self.delay = delay }

    public func connect(to location: Location) async throws {
        try await Task.sleep(for: delay)
        current = location
    }

    public func disconnect() { current = nil }

    public func measureServers() async -> ServerStatuses {
        ["us-nyc": .init(latencyMs: 36, load: 0.32), "us-lax": .init(latencyMs: 38, load: 0.41),
         "eu-lon": .init(latencyMs: 108, load: 0.28), "eu-ams": .init(latencyMs: 114, load: 0.19),
         "eu-fra": .init(latencyMs: 119, load: 0.35)]
    }

    public func measureSpeedMbps() async -> Double? { current.flatMap { speed[$0.id] } }
}

/// Demo rules: any site is blocked in New York and opens elsewhere. A host with "bank" is blocked everywhere.
/// A host with "down" is offline. The first hotel check asks for a login, the next one does not.
public actor DemoNetwork: NetworkChecker {
    private let tunnel: DemoTunnel
    private let delay: Duration
    private var loggedIn = false

    public init(tunnel: DemoTunnel, delay: Duration = .milliseconds(300)) {
        self.tunnel = tunnel
        self.delay = delay
    }

    public func check(site: URL) async -> SiteCheck {
        try? await Task.sleep(for: delay)
        let host = site.host ?? ""
        if host.contains("down") { return .down }
        if host.contains("bank") { return .blocked }
        return await tunnel.current == .newYork ? .blocked : .opens
    }

    public func needsWiFiLogin() async -> Bool {
        try? await Task.sleep(for: delay)
        defer { loggedIn = true }
        return !loggedIn
    }

    public func isStable() async -> Bool {
        try? await Task.sleep(for: delay)
        return await tunnel.current != nil
    }
}
