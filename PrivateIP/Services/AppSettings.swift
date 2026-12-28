import Foundation

struct AppSettings: Codable, Equatable {
    var onboarded = false
    var allowedVPN = false
    var killSwitch = false
    var autoReconnect = true
    var publicWiFi = true
    var aiAutoFix = true
    var renewalReminder = true
    /// Nil means the app picks the fastest city.
    var locationID: String?

    private static let key = "settings"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    static func erase() { UserDefaults.standard.removeObject(forKey: key) }
}
