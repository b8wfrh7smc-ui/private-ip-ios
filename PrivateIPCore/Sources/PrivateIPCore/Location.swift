import Foundation

public enum Region: String, CaseIterable, Codable, Sendable {
    case unitedStates = "United States"
    case canada = "Canada"
    case europe = "Europe"
    case asia = "Asia"
    case other = "Other"

    /// A newer hub may send a region this version does not know.
    public init(from decoder: Decoder) throws {
        self = Region(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

public struct Location: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let city: String
    public let shortName: String
    public let region: Region
    public let latitude: Double
    public let longitude: Double

    public init(id: String, city: String, shortName: String, region: Region, latitude: Double, longitude: Double) {
        (self.id, self.city, self.shortName, self.region, self.latitude, self.longitude) = (id, city, shortName, region, latitude, longitude)
    }

    // The five cities of the demo. The real list comes from the hub.
    public static let newYork = Location(id: "us-nyc", city: "New York", shortName: "New York", region: .unitedStates, latitude: 40.71, longitude: -74.01)
    public static let losAngeles = Location(id: "us-lax", city: "Los Angeles", shortName: "L.A.", region: .unitedStates, latitude: 34.05, longitude: -118.24)
    public static let london = Location(id: "eu-lon", city: "London", shortName: "London", region: .europe, latitude: 51.51, longitude: -0.13)
    public static let amsterdam = Location(id: "eu-ams", city: "Amsterdam", shortName: "Amsterdam", region: .europe, latitude: 52.37, longitude: 4.90)
    public static let frankfurt = Location(id: "eu-fra", city: "Frankfurt", shortName: "Frankfurt", region: .europe, latitude: 50.11, longitude: 8.68)

    public static let demo: [Location] = [.newYork, .losAngeles, .london, .amsterdam, .frankfurt]
}

/// One live measurement of a server.
public struct ServerStatus: Equatable, Sendable {
    public let latencyMs: Int
    /// 0...1
    public let load: Double

    public init(latencyMs: Int, load: Double) {
        self.latencyMs = latencyMs
        self.load = min(max(load, 0), 1)
    }

    /// Lower is better. A nearly full server costs more than its delay alone suggests.
    var score: Double { Double(latencyMs) * (1 + load * load) }
}

public typealias ServerStatuses = [Location.ID: ServerStatus]

/// The cities that are online, and a measurement for each one that answered.
public struct Fleet: Equatable, Sendable {
    public var locations: [Location]
    public var statuses: ServerStatuses

    public init(locations: [Location] = [], statuses: ServerStatuses = [:]) {
        self.locations = locations
        self.statuses = statuses
    }

    /// Fastest first. Only cities that answered.
    public var ranked: [Location] { ServerPicker.ranked(statuses, among: locations) }
}

public enum ServerPicker {
    /// Fastest first. Servers with no measurement are left out: we never guess.
    public static func ranked(_ statuses: ServerStatuses, among locations: [Location]) -> [Location] {
        locations
            .compactMap { l in statuses[l.id].map { (l, $0.score) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}
