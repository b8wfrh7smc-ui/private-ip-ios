import XCTest
@testable import PrivateIPCore

private final class MemorySecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func get(_ name: String) -> Data? { lock.withLock { values[name] } }
    func set(_ name: String, _ value: Data?) { lock.withLock { values[name] = value } }
}

private actor FakeSystem: VPNSystem {
    var started: [TunnelConfig] = [], refuse = 0
    func refuse(_ n: Int) { refuse = n }
    func askPermission() -> Bool { true }
    func start(_ config: TunnelConfig, _ options: VPNOptions) throws {
        if refuse > 0 { refuse -= 1; throw TunnelError.unreachable }
        started.append(config)
    }
    func stop(_ options: VPNOptions) {}
    func apply(_ options: VPNOptions) {}
    func remove() {}
    func state() -> TunnelState { .off }
    nonisolated func states() -> AsyncStream<TunnelState> { AsyncStream { $0.finish() } }
    func delays(_ hosts: [String: String]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: hosts.filter { $0.value != "203.0.113.3" }.map { ($0.key, Int($0.value.suffix(1))! * 20) })
    }
    func speedMbps() -> Double? { nil }
    func isMetered() -> Bool { false }
}

/// Runs against the real hub: `go run ./cmd/testhub DIR` in server/, then HUB_TEST_DIR=DIR swift test.
final class HubTests: XCTestCase {
    private var dir: URL!
    private let api = HubAPI(base: URL(string: "http://127.0.0.1:8099")!)
    private static let counter = MemorySecrets()

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["HUB_TEST_DIR"] else { throw XCTSkip("no test hub") }
        dir = URL(fileURLWithPath: path)
    }

    private func purchase(_ name: String, _ id: String) throws -> SignedPurchase {
        SignedPurchase(jws: try String(contentsOf: dir.appendingPathComponent("\(name).jws"), encoding: .utf8), originalID: id, transactionID: id)
    }

    private func phone(_ purchase: SignedPurchase?, _ secrets: MemorySecrets = MemorySecrets()) -> DeviceAccount {
        DeviceAccount(api: api, secrets: secrets, kind: "iPhone",
                      newKey: { let k = Data((0..<32).map { _ in UInt8.random(in: 0...255) }); return (k, Data(k.reversed())) },
                      purchase: { purchase })
    }

    func testWholeLife() async throws {
        let bought = try purchase("active", "1001")
        let secrets = MemorySecrets(), system = FakeSystem()
        let first = phone(bought, secrets)
        let tunnel = HubTunnel(account: first, system: system, cache: secrets)

        let fleet = await tunnel.measureServers()
        XCTAssertEqual(fleet.locations.map(\.city), ["New York", "Amsterdam", "Singapore"])
        XCTAssertEqual(fleet.locations.last?.region, .asia)
        XCTAssertNil(fleet.statuses[fleet.locations[2].id], "a server that did not answer has no number")
        try await tunnel.connect(to: fleet.locations[1])
        let config = await system.started[0]
        XCTAssertEqual(config.servers.map(\.location.city), ["Amsterdam", "New York"], "the others are there to move to")
        XCTAssertTrue(config.ipv4.hasPrefix("10.66."))
        XCTAssertEqual(TunnelConfig(data: config.data), config)
        XCTAssertNotNil(secrets.get(DeviceAccount.privateKeyName))

        // Two calls at once must not use up two devices.
        async let a = first.registration(), b = first.registration()
        let (x, y) = try await (a, b)
        XCTAssertEqual(x, y)
        var list = try await first.devices()
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list[0].current)

        // Five devices is the limit. The sixth sees them and can take a place.
        var others: [DeviceAccount] = []
        for _ in 0..<4 { let p = phone(bought); _ = try await p.registration(); others.append(p) }
        let sixth = phone(bought)
        do { _ = try await sixth.registration(); XCTFail("six devices") } catch HubError.tooManyDevices(let full) {
            XCTAssertEqual(full.count, 5)
            try await sixth.replace(device: full[0].id)
        }
        // The first one was removed. When the server stops answering it, it finds out, and frees a place first here.
        try await others[0].remove(device: others[0].devices().first { $0.current }!.id)
        await system.refuse(1)
        try await tunnel.connect(to: fleet.locations[0])
        list = try await first.devices()
        XCTAssertEqual(list.count, 5)

        // Support.
        try await first.send("Hello “there”")
        let messages = try await sixth.messages()
        XCTAssertEqual(messages.map(\.text), ["Hello “there”"])
        XCTAssertFalse(messages[0].fromSupport)
        XCTAssertLessThan(abs(messages[0].at.timeIntervalSinceNow), 60)

        // Delete my data removes everything, also for the other devices.
        try await first.deleteEverything()
        XCTAssertNil(secrets.get(DeviceAccount.privateKeyName))
        XCTAssertNil(secrets.get("registration"))
        do { _ = try await api.messages(token: x.token); XCTFail() } catch { XCTAssertEqual(error as? HubError, .signedOut) }
        try await sixth.deleteEverything()
    }

    func testRefusals() async throws {
        do { _ = try await phone(try purchase("ended", "1002")).registration(); XCTFail() } catch { XCTAssertEqual(error as? HubError, .noPlan) }
        do { _ = try await phone(.init(jws: "a.b.c", originalID: "1", transactionID: "1")).registration(); XCTFail() } catch { XCTAssertEqual(error as? HubError, .badPurchase) }
        do { _ = try await phone(nil).registration(); XCTFail() } catch { XCTAssertEqual(error as? HubError, .noPlan) }
        let away = HubAPI(base: URL(string: "http://127.0.0.1:9")!)
        do { _ = try await away.servers(); XCTFail() } catch { XCTAssertEqual(error as? HubError, .offline) }
    }
}
