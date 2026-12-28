import XCTest
@testable import PrivateIPCore

@MainActor private final class FakePlan: PlanSource {
    var next: Entitlement? = Entitlement(productID: "y", expires: .distantFuture, isTrial: false, renews: true)
    private(set) var entitlement: Entitlement?
    var delay = Duration.zero
    private var isReady = false
    func ready() async {
        guard !isReady else { return }
        try? await Task.sleep(for: delay)
        isReady = true
        entitlement = next
    }
    func refreshEntitlement() async { entitlement = next }
}

@MainActor private final class FakeNotifier: Notifier {
    var allowed = true
    var pauses: [Date?] = []
    func renewal(_ entitlement: Entitlement?) async -> Bool { entitlement == nil || allowed }
    func pauseEnds(_ date: Date?) async { pauses.append(date) }
}

/// Records overlap: the real iPhone VPN must never be started and stopped at the same time.
private actor SlowTunnel: Tunnel {
    nonisolated let isDemo = false
    nonisolated let stream: AsyncStream<TunnelState>
    nonisolated let push: AsyncStream<TunnelState>.Continuation
    var now = TunnelState.off
    var running = 0, overlapped = false, asks = true, removed = false
    var fails: [Location: TunnelError] = [:]
    var speeds: [Location: Double] = [:]
    var log: [String] = []
    init() { (stream, push) = AsyncStream.makeStream() }

    private func work(_ body: () throws -> Void) async throws {
        running += 1
        if running > 1 { overlapped = true }
        defer { running -= 1 }
        try? await Task.sleep(for: .milliseconds(20))
        // Like the real one: finishing takes a moment even when cancelled.
        await Task { try? await Task.sleep(for: .milliseconds(10)) }.value
        try body()
    }
    func set(_ change: @Sendable (isolated SlowTunnel) -> Void) { change(self) }
    func askPermission() -> Bool { asks }
    func connect(to l: Location) async throws {
        try await work {
            try Task.checkCancellation()
            if let e = fails[l] { throw e }
            now = .on(l, since: Date(timeIntervalSince1970: 1)); log.append(l.id)
        }
    }
    func disconnect() async { try? await work { now = .off; log.append("off") } }
    func measureServers() -> Fleet {
        Fleet(locations: Location.demo, statuses: ["us-nyc": .init(latencyMs: 30, load: 0), "us-lax": .init(latencyMs: 60, load: 0), "eu-lon": .init(latencyMs: 90, load: 0)])
    }
    func measureSpeedMbps() -> Double? { if case .on(let l, _) = now { speeds[l] ?? 100 } else { nil } }
    func isMetered() -> Bool { false }
    func state() -> TunnelState { now }
    nonisolated func states() -> AsyncStream<TunnelState> { stream }
    func use(_ options: VPNOptions) {}
    func remove() { removed = true; now = .off }
}

private struct Net: NetworkChecker {
    var opens = true
    func check(site: URL) async -> SiteCheck { try? await Task.sleep(for: .milliseconds(20)); return opens ? .opens : .blocked }
    func needsWiFiLogin() async -> Bool { false }
    func isStable() async -> Bool { true }
}

private actor FakeBackend: Backend {
    var offline = false, deleted = false, renewals = 0, replaced: [String] = []
    var list: [SupportMessage] = []
    func go(offline: Bool) { self.offline = offline }
    private func check() throws { if offline { throw HubError.offline } }
    func messages() throws -> [SupportMessage] { try check(); return list }
    func send(_ text: String) throws { try check(); list.append(.init(id: list.count, fromSupport: false, text: text, at: Date())) }
    func devices() throws -> [DeviceInfo] { try check(); return [] }
    func remove(device id: String) throws { try check() }
    func replace(device id: String) throws { try check(); replaced.append(id) }
    func deleteEverything() throws { try check(); deleted = true }
    func planChanged() { renewals += 1 }
}

@MainActor
final class AppModelTests: XCTestCase {
    private let tunnel = SlowTunnel(), backend = FakeBackend()
    private let plan = FakePlan(), notifier = FakeNotifier()
    private var store: UserDefaults!

    private func make(allowed: Bool = true, opens: Bool = true) async -> AppModel {
        let name = "test-\(UUID().uuidString)"
        store = UserDefaults(suiteName: name)!
        var s = AppSettings()
        s.allowedVPN = allowed
        s.onboarded = allowed
        s.save(store)
        return AppModel(tunnel: tunnel, network: Net(opens: opens), backend: backend, plan: plan, notifier: notifier, store: store)
    }
    private func city(_ m: AppModel) -> Location? { if case .on(let l, _) = m.connection { l } else { nil } }

    func testConnectsToTheFastest() async {
        let m = await make()
        await m.start()
        XCTAssertEqual(m.locationsText, "Five fast locations")
        m.connect()
        XCTAssertEqual(m.connection, .connecting(.newYork))
        await m.idle()
        XCTAssertEqual(city(m), .newYork)
        XCTAssertEqual(m.speedMbps, 100)
    }

    /// Audit: a paying user who tapped Connect right after launch saw the price screen.
    func testPayingUserIsNotSentToThePriceScreenWhileThePlanLoads() async {
        plan.delay = .milliseconds(100)
        let m = await make()
        m.connect()
        await m.idle()
        XCTAssertNil(m.cover)
        XCTAssertEqual(city(m), .newYork)
    }

    func testNoPlanShowsThePrice() async {
        plan.next = nil
        let m = await make()
        m.connect()
        await m.idle()
        XCTAssertEqual(m.cover, .paywall)
        XCTAssertEqual(m.connection, .off)
        m.cover = nil
        m.startFix(.slow)
        await m.idle()
        XCTAssertEqual(m.cover, .paywall)
        XCTAssertNil(m.fix)
    }

    /// Audit: quick taps could start and stop the tunnel at the same time and leave the screen wrong.
    func testQuickTapsNeverOverlapAndTheLastOneWins() async {
        let m = await make()
        await m.start()
        for step in 0..<40 {
            switch step % 5 {
            case 0: m.connect(to: .losAngeles)
            case 1: m.disconnect()
            case 2: m.startFix(.siteBlocked(URL(string: "https://a.com")!))
            case 3: m.closeFix()
            default: m.connect(to: .london)
            }
            if step % 3 == 0 { try? await Task.sleep(for: .milliseconds(7)) }
        }
        await m.idle()
        let (overlapped, now) = (await tunnel.overlapped, await tunnel.now)
        XCTAssertFalse(overlapped)
        XCTAssertEqual(city(m), .london)
        guard case .on(.london, _) = now else { return XCTFail("screen says London, tunnel says \(now)") }
        m.connect(to: .newYork); m.disconnect()
        await m.idle()
        let end = await tunnel.now
        XCTAssertEqual(end, .off)
        XCTAssertEqual(m.connection, .off)
    }

    func testCancelledFixGoesBackToTheOldCity() async {
        let m = await make(opens: false)
        m.connect(to: .london)
        await m.idle()
        m.startFix(.siteBlocked(URL(string: "https://a.com")!))
        try? await Task.sleep(for: .milliseconds(90))
        m.closeFix()
        await m.idle()
        XCTAssertEqual(city(m), .london)
        XCTAssertNil(m.fix)
        XCTAssertNil(m.cover)
    }

    func testFailureTurnsTheVPNOffAndSaysSo() async {
        await tunnel.set { $0.fails = [.newYork: .unreachable] }
        let m = await make()
        await m.start()
        m.connect()
        await m.idle()
        XCTAssertEqual(m.connection, .off)
        XCTAssertTrue(m.alert?.contains("New York") ?? false)
    }

    func testTooManyDevices() async {
        let old = DeviceInfo(id: "d1", name: "iPhone", added: "2026-01-01", current: false)
        await tunnel.set { $0.fails = [.newYork: .tooManyDevices([old])] }
        let m = await make()
        await m.start()
        m.connect()
        await m.idle()
        XCTAssertEqual(m.cover, .deviceLimit)
        XCTAssertEqual(m.devices, [old])
        await tunnel.set { $0.fails = [:] }
        await m.replace(old)
        await m.idle()
        XCTAssertNil(m.cover)
        XCTAssertEqual(city(m), .newYork)
        let replaced = await backend.replaced
        XCTAssertEqual(replaced, ["d1"])
    }

    /// Audit: after a restart the app said "Not protected" while the VPN was on.
    func testFollowsTheRealVPN() async {
        await tunnel.set { $0.now = .on(.london, since: Date(timeIntervalSince1970: 5)) }
        let m = await make()
        await m.start()
        XCTAssertEqual(m.connection, .on(.london, since: Date(timeIntervalSince1970: 5)))
        tunnel.push.yield(.connecting(nil))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(m.connection, .connecting(.london))
        tunnel.push.yield(.off)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(m.connection, .off)
    }

    /// Audit: nothing happened when a plan ended while connected.
    func testPlanEndsWhileConnected() async {
        let m = await make()
        await m.start()
        m.connect()
        await m.idle()
        await m.activate()
        XCTAssertEqual(city(m), .newYork)
        plan.next = nil
        await m.activate()
        await m.idle()
        XCTAssertEqual(m.connection, .off)
        XCTAssertEqual(m.alert, "Your plan has ended, so the VPN is off.")
        let renewals = await backend.renewals
        XCTAssertGreaterThan(renewals, 0)
    }

    func testPauseComesBackAndIsAnnounced() async {
        let m = await make()
        m.connect(to: .london)
        await m.idle()
        m.pause(minutes: 0)
        guard case .paused(_, .london) = m.connection else { return XCTFail("\(m.connection)") }
        await m.idle()
        try? await Task.sleep(for: .milliseconds(50))
        await m.idle()
        XCTAssertEqual(city(m), .london)
        m.pause()
        await m.idle()
        guard case .paused = m.connection else { return XCTFail("a pause must survive the VPN turning off") }
        m.connect(to: .london)
        await m.idle()
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(notifier.pauses.count, 4)
        XCTAssertNil(notifier.pauses.last!, "no reminder for a pause that is over")
    }

    func testFixesOnlyPinACityWhenTheOldOneFailed() async {
        let m = await make()
        await m.start()
        m.startFix(.hotelWiFi)
        await m.idle()
        guard case .finished(_, .fixed) = m.fix else { return XCTFail("\(String(describing: m.fix))") }
        XCTAssertTrue(m.isAutomatic)
        await tunnel.set { $0.speeds = [.newYork: 10, .losAngeles: 80] }
        m.closeFix()
        m.startFix(.slow)
        await m.idle()
        XCTAssertEqual(city(m), .losAngeles)
        XCTAssertFalse(m.isAutomatic)
    }

    func testAutoFixLeavesAVerySlowServer() async {
        await tunnel.set { $0.speeds = [.newYork: 2, .losAngeles: 80] }
        let m = await make()
        m.connect()
        await m.idle()
        XCTAssertEqual(city(m), .losAngeles)
        XCTAssertTrue(m.isAutomatic)
        XCTAssertNil(m.cover, "works quietly")
        await tunnel.set { $0.speeds = [.newYork: 2, .losAngeles: 1, .london: 1] }
        m.connect(to: nil)
        await m.idle()
        XCTAssertEqual(city(m), .newYork, "nothing better, so back to the first")
    }

    func testMessagesAreOnlyShownWhenSent() async {
        let m = await make()
        await backend.go(offline: true)
        let failed = await m.send("hello")
        XCTAssertFalse(failed)
        XCTAssertNotNil(m.alert)
        await backend.go(offline: false)
        let ok = await m.send(" hello ")
        XCTAssertTrue(ok)
        XCTAssertEqual(m.messages.map(\.text), ["hello"])
    }

    func testDeleteMyDataNeverPretends() async {
        let m = await make()
        await m.start()
        m.connect()
        await m.idle()
        await backend.go(offline: true)
        await m.deleteMyData()
        XCTAssertTrue(m.settings.onboarded)
        XCTAssertTrue(m.alert?.hasPrefix("Nothing was deleted") ?? false)
        await backend.go(offline: false)
        await m.deleteMyData()
        XCTAssertEqual(m.settings, AppSettings())
        XCTAssertEqual(m.connection, .off)
        XCTAssertEqual(AppSettings.load(store), AppSettings())
        let (deleted, removed) = (await backend.deleted, await tunnel.removed)
        XCTAssertTrue(deleted && removed)
    }

    func testPermissionRefused() async {
        await tunnel.set { $0.asks = false }
        let m = await make(allowed: false)
        await m.finishOnboarding(allowed: true)
        XCTAssertFalse(m.settings.allowedVPN)
        XCTAssertFalse(m.settings.onboarded)
        XCTAssertNotNil(m.alert)
        await m.finishOnboarding(allowed: false)
        XCTAssertTrue(m.settings.onboarded)
    }

    func testReminderRefused() async {
        notifier.allowed = false
        let m = await make()
        await m.start()
        XCTAssertFalse(m.settings.renewalReminder)
        XCTAssertNotNil(m.alert)
    }
}
