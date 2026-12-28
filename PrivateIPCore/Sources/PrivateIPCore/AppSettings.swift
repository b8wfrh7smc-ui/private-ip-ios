import Foundation

public struct AppSettings: Codable, Equatable, Sendable {
    public var onboarded = false
    public var allowedVPN = false
    public var killSwitch = false
    public var autoReconnect = true
    public var publicWiFi = true
    public var aiAutoFix = true
    public var renewalReminder = true
    /// Nil means the app picks the fastest city.
    public var locationID: String?
    /// Wi-Fi names where the VPN does not turn on by itself. They stay on this iPhone.
    public var trustedWiFi: [String] = []

    public init() {}

    /// Settings from an older version may miss the newer ones.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func bool(_ key: CodingKeys, _ standard: Bool) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: key) ?? standard }
        onboarded = try bool(.onboarded, false)
        allowedVPN = try bool(.allowedVPN, false)
        killSwitch = try bool(.killSwitch, false)
        autoReconnect = try bool(.autoReconnect, true)
        publicWiFi = try bool(.publicWiFi, true)
        aiAutoFix = try bool(.aiAutoFix, true)
        renewalReminder = try bool(.renewalReminder, true)
        locationID = try c.decodeIfPresent(String.self, forKey: .locationID)
        trustedWiFi = try c.decodeIfPresent([String].self, forKey: .trustedWiFi) ?? []
    }

    public var vpn: VPNOptions {
        VPNOptions(killSwitch: killSwitch, autoReconnect: autoReconnect, publicWiFi: publicWiFi, autoFix: aiAutoFix, trustedWiFi: trustedWiFi)
    }

    private static let key = "settings"

    public static func load(_ store: UserDefaults = .standard) -> AppSettings {
        guard let data = store.data(forKey: key), let saved = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return saved
    }

    public func save(_ store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: Self.key) }
    }

    public static func erase(_ store: UserDefaults = .standard) { store.removeObject(forKey: key) }
}
