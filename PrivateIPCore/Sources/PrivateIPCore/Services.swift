import Foundation

public enum TunnelState: Equatable, Sendable {
    case off
    case connecting(Location?)
    case on(Location, since: Date)
}

/// The VPN connection. The app only talks to this. `HubTunnel` is the real one, `DemoTunnel` protects nothing.
public protocol Tunnel: Sendable {
    /// True when no traffic is really protected. The app must show this.
    var isDemo: Bool { get }
    /// Shows the iPhone's own question the first time. False if the user said no.
    func askPermission() async -> Bool
    /// Returns once the tunnel is up. Switches server if one is already connected.
    func connect(to location: Location) async throws
    func disconnect() async
    /// Live delay and load for every server that answers.
    func measureServers() async -> Fleet
    /// Real download speed through the current server.
    func measureSpeedMbps() async -> Double?
    /// True on mobile data, where speed tests cost the user money.
    func isMetered() async -> Bool
    func state() async -> TunnelState
    /// Changes the app did not make, such as the iPhone reconnecting by itself.
    func states() -> AsyncStream<TunnelState>
    func use(_ options: VPNOptions) async
    /// Removes the VPN from the iPhone's settings.
    func remove() async
}

public enum TunnelError: Error, Equatable {
    case unreachable
    case noPlan
    case notAllowed
    case tooManyDevices([DeviceInfo])
}

public enum SiteCheck: Equatable, Sendable {
    case opens
    case blocked
    /// The site answers nobody, so changing server cannot help.
    case down

    /// What an answer from the site means. `status` is nil when there was no answer.
    public static func from(status: Int?, nameNotFound: Bool = false) -> SiteCheck {
        guard let status else { return nameNotFound ? .down : .blocked }
        switch status {
        case 403, 429, 451: return .blocked
        case 500...: return .down
        default: return .opens // also 401 and 404: the site did answer us
        }
    }
}

public protocol NetworkChecker: Sendable {
    /// Loads the site through the current server.
    func check(site: URL) async -> SiteCheck
    /// True when the Wi-Fi wants a login page before it gives internet. Only right while the VPN is off.
    func needsWiFiLogin() async -> Bool
    /// True if the connection stays up for a short test.
    func isStable() async -> Bool
}

/// What the user chose in Settings.
public struct VPNOptions: Equatable, Sendable {
    public var killSwitch, autoReconnect, publicWiFi, autoFix: Bool
    public var trustedWiFi: [String]

    public init(killSwitch: Bool = false, autoReconnect: Bool = true, publicWiFi: Bool = true, autoFix: Bool = true, trustedWiFi: [String] = []) {
        self.killSwitch = killSwitch
        self.autoReconnect = autoReconnect
        self.publicWiFi = publicWiFi
        self.autoFix = autoFix
        self.trustedWiFi = trustedWiFi
    }
}

/// When the iPhone turns the VPN on by itself. The first rule that fits is used.
public enum OnDemandRule: Equatable, Sendable {
    case connectAlways
    case ignoreWiFi([String])
    case connectOnWiFi
    case ignoreRest

    /// - Parameters:
    ///   - wantsOn: the user turned the VPN on.
    ///   - offHere: the Wi-Fi the user turned it off on. Without this it would come straight back on.
    ///   - canReadWiFi: false if the iPhone does not tell us the name of the current Wi-Fi.
    public static func rules(_ options: VPNOptions, wantsOn: Bool, offHere: String?, canReadWiFi: Bool) -> [OnDemandRule] {
        if wantsOn && options.autoReconnect { return [.connectAlways] }
        guard options.publicWiFi, wantsOn || canReadWiFi else { return [] }
        let leaveAlone = options.trustedWiFi + (wantsOn ? [] : [offHere].compactMap { $0 })
        return (leaveAlone.isEmpty ? [] : [.ignoreWiFi(leaveAlone)]) + [.connectOnWiFi, .ignoreRest]
    }
}
