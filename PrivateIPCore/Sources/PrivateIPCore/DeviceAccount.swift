import Foundation

/// The purchase as Apple signed it. This is all the hub needs to know who may connect.
public struct SignedPurchase: Equatable, Sendable {
    public let jws: String
    /// Stays the same for the life of a subscription.
    public let originalID: String
    /// New with every renewal.
    public let transactionID: String

    public init(jws: String, originalID: String, transactionID: String) {
        self.jws = jws
        self.originalID = originalID
        self.transactionID = transactionID
    }
}

/// Small secrets that stay on this iPhone. The app uses the Keychain.
public protocol SecretStore: Sendable {
    func get(_ name: String) -> Data?
    func set(_ name: String, _ value: Data?)
}

/// Things on the hub that belong to this customer.
public protocol Backend: Sendable {
    func messages() async throws -> [SupportMessage]
    func send(_ text: String) async throws
    func devices() async throws -> [DeviceInfo]
    func remove(device id: String) async throws
    /// Adds this iPhone in place of another device.
    func replace(device id: String) async throws
    func deleteEverything() async throws
    /// Call after a renewal, so the hub hears about it even if Apple's message is late.
    func planChanged() async
}

/// Registers this iPhone with the hub and keeps its key and token.
public actor DeviceAccount: Backend {
    public typealias NewKey = @Sendable () -> (privateKey: Data, publicKey: Data)
    /// The tunnel extension reads this one too.
    public static let privateKeyName = "wireguard-key"

    private struct Saved: Codable {
        var registration: Registration
        var purchaseID: String
        var transactionID: String
    }

    let api: HubAPI
    private let secrets: any SecretStore
    private let kind: String
    private let newKey: NewKey
    private let purchase: @Sendable () async -> SignedPurchase?
    private var inFlight: Task<Registration, Error>?

    /// - Parameter kind: "iPhone" or "iPad". Never the name the owner gave it.
    public init(api: HubAPI, secrets: any SecretStore, kind: String, newKey: @escaping NewKey, purchase: @escaping @Sendable () async -> SignedPurchase?) {
        self.api = api
        self.secrets = secrets
        self.kind = kind
        self.newKey = newKey
        self.purchase = purchase
    }

    /// Two calls at the same time share one registration.
    func registration(replacing old: String? = nil) async throws -> Registration {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await register(replacing: old) }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    /// Looks at the hub again after a failed connection. True if this iPhone had to be added again.
    func repair() async throws -> Bool {
        guard let saved else { return false }
        do {
            _ = try await api.devices(token: saved.registration.token)
            return false
        } catch HubError.signedOut {
            self.saved = nil
            _ = try await registration()
            return true
        }
    }

    private func register(replacing old: String?) async throws -> Registration {
        guard let purchase = await purchase() else {
            throw HubError.noPlan
        }
        if let saved, saved.purchaseID == purchase.originalID, old == nil {
            if saved.transactionID == purchase.transactionID { return saved.registration }
            do {
                try await api.updatePlan(transaction: purchase.jws, token: saved.registration.token)
                self.saved?.transactionID = purchase.transactionID
                return saved.registration
            } catch HubError.signedOut, HubError.badPurchase {
                // Removed from another device, or a different purchase. Register again below.
            }
        }
        let result: Registration
        do {
            result = try await api.register(transaction: purchase.jws, publicKey: publicKey(), name: kind, replacing: old)
        } catch HubError.keyInUse {
            forgetKey()
            result = try await api.register(transaction: purchase.jws, publicKey: publicKey(), name: kind, replacing: old)
        }
        saved = Saved(registration: result, purchaseID: purchase.originalID, transactionID: purchase.transactionID)
        return result
    }

    private var saved: Saved? {
        get { secrets.get("registration").flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }
        set { secrets.set("registration", newValue.flatMap { try? JSONEncoder().encode($0) }) }
    }

    private func publicKey() -> String {
        if let known = secrets.get("wireguard-public"), secrets.get(Self.privateKeyName) != nil { return known.base64EncodedString() }
        let key = newKey()
        secrets.set(Self.privateKeyName, key.privateKey)
        secrets.set("wireguard-public", key.publicKey)
        return key.publicKey.base64EncodedString()
    }

    private func forgetKey() {
        secrets.set(Self.privateKeyName, nil)
        secrets.set("wireguard-public", nil)
    }

    // MARK: Backend

    /// Support and "Delete my data" keep working after a plan ends, with the token we already have.
    private func token() async throws -> String {
        if await purchase() == nil, let saved { return saved.registration.token }
        return try await registration().token
    }

    public func messages() async throws -> [SupportMessage] { try await api.messages(token: token()) }
    public func send(_ text: String) async throws { try await api.send(text, token: token()) }
    public func devices() async throws -> [DeviceInfo] { try await api.devices(token: token()) }
    public func remove(device id: String) async throws { try await api.remove(device: id, token: token()) }
    public func replace(device id: String) async throws { _ = try await registration(replacing: id) }
    public func planChanged() async { if saved != nil { _ = try? await registration() } }

    public func deleteEverything() async throws {
        if let saved {
            do { try await api.deleteAccount(token: saved.registration.token) } catch HubError.signedOut {}
        }
        saved = nil
        forgetKey()
    }
}
