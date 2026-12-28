import Foundation

/// The VPN connection. The app only talks to this, so the real WireGuard tunnel can replace the demo one.
public protocol Tunnel: Sendable {
    /// True when no traffic is really protected. The app must show this.
    var isDemo: Bool { get }
    /// Returns once the tunnel is up. Switches server if one is already connected.
    func connect(to location: Location) async throws
    func disconnect() async
    /// Live delay and load for every server that answers.
    func measureServers() async -> ServerStatuses
    /// Real download speed through the current server.
    func measureSpeedMbps() async -> Double?
}

public enum SiteCheck: Equatable, Sendable {
    case opens
    case blocked
    /// The site answers nobody, so changing server cannot help.
    case down
}

public protocol NetworkChecker: Sendable {
    /// Loads the site through the current server.
    func check(site: URL) async -> SiteCheck
    /// True when the Wi-Fi wants a login page before it gives internet.
    func needsWiFiLogin() async -> Bool
    /// True if the connection stays up for a short test.
    func isStable() async -> Bool
}

public enum TunnelError: Error { case unreachable }
