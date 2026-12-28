import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One VPN server as the hub lists it.
public struct HubServer: Codable, Equatable, Sendable {
    public let id, city, shortName: String
    public let region: Region
    public let latitude, longitude: Double
    public let host: String
    public let port: Int
    public let publicKey: String
    public let load: Double

    public var location: Location {
        Location(id: id, city: city, shortName: shortName, region: region, latitude: latitude, longitude: longitude)
    }
}

public struct Registration: Codable, Equatable, Sendable {
    public let token, id, ipv4, ipv6: String
}

public struct DeviceInfo: Codable, Identifiable, Equatable, Sendable {
    public let id, name, added: String
    public let current: Bool
}

public struct SupportMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: Int
    public let fromSupport: Bool
    public let text: String
    public let at: Date
}

public enum HubError: Error, Equatable {
    case offline, noPlan, badPurchase, keyInUse, signedOut, slowDown, other
    case tooManyDevices([DeviceInfo])
}

/// The hub's API. See server/internal/hub/api.go.
public struct HubAPI: Sendable {
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    let base: URL
    let send: Send

    public init(base: URL, send: @escaping Send = HubAPI.network) {
        self.base = base
        self.send = send
    }

    /// No cookies and nothing saved on the iPhone.
    public static let network: Send = { request in
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    public func servers() async throws -> [HubServer] {
        struct Answer: Decodable { let servers: [HubServer] }
        return try await call("GET", "v1/servers", as: Answer.self).servers
    }

    public func register(transaction: String, publicKey: String, name: String, replacing old: String? = nil) async throws -> Registration {
        var body = ["transaction": transaction, "publicKey": publicKey, "name": name]
        body["replace"] = old
        return try await call("POST", "v1/devices", body: body, as: Registration.self)
    }

    public func updatePlan(transaction: String, token: String) async throws {
        _ = try await raw("POST", "v1/plan", token: token, body: ["transaction": transaction])
    }

    public func devices(token: String) async throws -> [DeviceInfo] {
        struct Answer: Decodable { let devices: [DeviceInfo] }
        return try await call("GET", "v1/devices", token: token, as: Answer.self).devices
    }

    public func remove(device id: String, token: String) async throws { _ = try await raw("DELETE", "v1/devices/\(id)", token: token) }

    public func messages(token: String) async throws -> [SupportMessage] {
        struct Answer: Decodable { let messages: [SupportMessage] }
        return try await call("GET", "v1/messages", token: token, as: Answer.self).messages
    }

    public func send(_ text: String, token: String) async throws { _ = try await raw("POST", "v1/messages", token: token, body: ["text": text]) }

    public func deleteAccount(token: String) async throws { _ = try await raw("DELETE", "v1/account", token: token) }

    private func call<T: Decodable>(_ method: String, _ path: String, token: String? = nil, body: [String: String]? = nil, as type: T.Type) async throws -> T {
        let data = try await raw(method, path, token: token, body: body)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode(type, from: data) } catch { throw HubError.other }
    }

    private func raw(_ method: String, _ path: String, token: String? = nil, body: [String: String]? = nil) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 15)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, status: Int
        do { (data, status) = try await send(request) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw HubError.offline
        }
        guard !(200..<300).contains(status) else { return data }
        struct Problem: Decodable { let error: String; let devices: [DeviceInfo]? }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        switch problem?.error {
        case "no_plan": throw HubError.noPlan
        case "bad_purchase": throw HubError.badPurchase
        case "too_many_devices": throw HubError.tooManyDevices(problem?.devices ?? [])
        case "key_in_use": throw HubError.keyInUse
        case "signed_out": throw HubError.signedOut
        case "slow_down": throw HubError.slowDown
        default: throw HubError.other
        }
    }
}
