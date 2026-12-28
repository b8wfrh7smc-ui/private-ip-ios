import XCTest
@testable import PrivateIPCore

private let site = URL(string: "https://example.com")!

extension Tunnel {
    func askPermission() async -> Bool { true }
    func isMetered() async -> Bool { false }
    func state() async -> TunnelState { .off }
    func states() -> AsyncStream<TunnelState> { AsyncStream { $0.finish() } }
    func use(_ options: VPNOptions) async {}
    func remove() async {}
}

/// Scriptable fake: which servers connect, open the site, and stay up.
private actor Fake: Tunnel, NetworkChecker {
    nonisolated let isDemo = false
    var current: Location?
    var history: [Location] = []
    var opensIn: [Location] = [], refuses: [Location] = [], stableIn: [Location] = Location.demo
    var statuses: ServerStatuses = [:]
    var speeds: [Location: Double] = [:]
    var down = false, login = false
    /// Site opens during testing but fails when checked again.
    var flaky: Location?
    private var visits: [Location: Int] = [:]

    init(current: Location? = .newYork, _ setUp: (isolated Fake) -> Void = { _ in }) async {
        self.current = current
        for (i, l) in Location.demo.enumerated() { statuses[l.id] = ServerStatus(latencyMs: 30 + i * 20, load: 0.2) }
        setUp(self)
    }
    func connect(to l: Location) async throws {
        try Task.checkCancellation()
        if refuses.contains(l) { throw TunnelError.unreachable }
        current = l; history.append(l)
    }
    func disconnect() { current = nil }
    func measureServers() -> Fleet { Fleet(locations: Location.demo, statuses: statuses) }
    func measureSpeedMbps() -> Double? { current.flatMap { speeds[$0] } }
    func check(site: URL) -> SiteCheck {
        guard let current else { return .blocked }
        if down { return .down }
        visits[current, default: 0] += 1
        if flaky == current, visits[current]! > 1 { return .blocked }
        return opensIn.contains(current) ? .opens : .blocked
    }
    func needsWiFiLogin() -> Bool { login && current == nil }
    func isStable() -> Bool { current.map(stableIn.contains) ?? false }
}

private actor Log { var last: [FixStep] = []; func set(_ s: [FixStep]) { last = s } }

final class FixEngineTests: XCTestCase {
    private func run(_ f: Fake, _ p: Problem, from: Location? = .newYork, log: Log = Log()) async throws -> FixOutcome {
        try await FixEngine(tunnel: f, network: f).fix(p, current: from) { await log.set($0) }
    }

    func testBlockedSitePicksFastestServerThatOpensIt() async throws {
        let f = await Fake { $0.opensIn = [.amsterdam, .losAngeles] }
        let log = Log()
        guard case .fixed(let title, let server, let from, let tests, _) = try await run(f, .siteBlocked(site), log: log) else { return XCTFail() }
        XCTAssertEqual(title, "Site unblocked")
        XCTAssertEqual(server, .losAngeles)
        XCTAssertEqual(from, .newYork)
        XCTAssertEqual(tests.map(\.works), [false, true, false, true, false])
        let current = await f.current
        XCTAssertEqual(current, .losAngeles, "user must end up on the server we claim")
        let steps = await log.last
        XCTAssertTrue(steps.allSatisfy { $0.state == .done })
    }

    func testBlockedEverywhereIsNeverCalledFixed() async throws {
        let f = await Fake()
        guard case .notFixed(let title, _, let tests) = try await run(f, .siteBlocked(site)) else { return XCTFail() }
        XCTAssertEqual(title, "Still blocked")
        XCTAssertEqual(tests.count, 5)
        XCTAssertFalse(tests.contains(where: \.works))
    }

    func testFinalCheckFailureFallsBackToNextServer() async throws {
        let f = await Fake { $0.opensIn = [.losAngeles, .london]; $0.flaky = .losAngeles }
        guard case .fixed(_, let server, _, let tests, _) = try await run(f, .siteBlocked(site)) else { return XCTFail() }
        XCTAssertEqual(server, .london)
        XCTAssertEqual(tests.first { $0.location == .losAngeles }?.works, false)
    }

    func testFinalCheckFailureWithNoOtherServerIsNotFixed() async throws {
        let f = await Fake { $0.opensIn = [.losAngeles]; $0.flaky = .losAngeles }
        guard case .notFixed(_, _, let tests) = try await run(f, .siteBlocked(site)) else { return XCTFail() }
        XCTAssertFalse(tests.contains(where: \.works))
    }

    func testSiteThatIsDownDoesNotTryServers() async throws {
        let f = await Fake { $0.down = true }
        guard case .notFixed(let title, _, _) = try await run(f, .siteBlocked(site)) else { return XCTFail() }
        XCTAssertEqual(title, "Site is down")
        let history = await f.history
        XCTAssertTrue(history.isEmpty)
    }

    func testSiteFixConnectsFirstWhenVPNIsOff() async throws {
        let f = await Fake(current: nil) { $0.opensIn = [.newYork] }
        guard case .fixed(let title, let server, _, _, _) = try await run(f, .siteBlocked(site), from: nil) else { return XCTFail() }
        XCTAssertEqual(title, "Site opens")
        XCTAssertEqual(server, .newYork)
    }

    func testUnreachableServersCountAsNotWorking() async throws {
        let f = await Fake { $0.opensIn = [.losAngeles, .frankfurt]; $0.refuses = [.losAngeles] }
        guard case .fixed(_, let server, _, _, _) = try await run(f, .siteBlocked(site)) else { return XCTFail() }
        XCTAssertEqual(server, .frankfurt)
    }

    func testSlowMovesOnlyIfMeasuredFaster() async throws {
        let fast = await Fake { $0.speeds = [.newYork: 20, .losAngeles: 200] }
        guard case .fixed(_, let server, _, _, _) = try await run(fast, .slow) else { return XCTFail() }
        XCTAssertEqual(server, .losAngeles)
        let same = await Fake { $0.speeds = [.newYork: 200, .losAngeles: 201] }
        guard case .notFixed = try await run(same, .slow) else { return XCTFail("1 Mbps more is not a fix") }
        let unknown = await Fake()
        guard case .notFixed = try await run(unknown, .slow) else { return XCTFail("no measurement is not a fix") }
        let noBefore = await Fake { $0.speeds = [.losAngeles: 200] }
        guard case .notFixed = try await run(noBefore, .slow) else { return XCTFail("can't say faster without knowing the old speed") }
        let third = await Fake { $0.speeds = [.newYork: 20, .losAngeles: 15, .amsterdam: 90] }
        guard case .fixed(_, .amsterdam, _, _, _) = try await run(third, .slow) else { return XCTFail("tries more than one server") }
        let off = await Fake(current: nil) { $0.speeds = [.newYork: 50] }
        guard case .fixed(let title, .newYork, nil, _, _) = try await run(off, .slow, from: nil) else { return XCTFail() }
        XCTAssertFalse(title.contains("aster"), "nothing to compare with")
    }

    func testDrops() async throws {
        let ok = await Fake()
        guard case .fixed(_, let same, let from, _, _) = try await run(ok, .drops) else { return XCTFail() }
        XCTAssertEqual(same, .newYork); XCTAssertNil(from)
        let moved = await Fake { $0.stableIn = [.london] }
        guard case .fixed(_, let server, _, _, _) = try await run(moved, .drops) else { return XCTFail() }
        XCTAssertEqual(server, .london)
        let never = await Fake { $0.stableIn = [] }
        guard case .notFixed = try await run(never, .drops) else { return XCTFail() }
    }

    func testHotelLoginTurnsVPNOffThenReconnects() async throws {
        let f = await Fake { $0.login = true }
        let first = try await run(f, .hotelWiFi)
        XCTAssertEqual(first, .needsWiFiLogin)
        let off = await f.current
        XCTAssertNil(off)
        let g = await Fake(current: nil)
        guard case .fixed = try await run(g, .hotelWiFi, from: nil) else { return XCTFail() }
    }

    func testNoServersAnswer() async throws {
        for p in [Problem.siteBlocked(site), .slow, .drops, .hotelWiFi] {
            let f = await Fake(current: nil) { $0.statuses = [:] }
            guard case .notFixed = try await run(f, p, from: nil) else { return XCTFail("\(p)") }
        }
    }

    func testCancelThrows() async throws {
        // Cancelled while connecting (VPN off), and cancelled while checking the site (VPN on).
        for (current, connect, check) in [(nil, 30, 0), (Location.newYork, 0, 30)] as [(Location?, Int, Int)] {
            let tunnel = DemoTunnel(delay: .seconds(connect))
            let engine = FixEngine(tunnel: tunnel, network: DemoNetwork(tunnel: tunnel, delay: .seconds(check)))
            let task = Task { try await engine.fix(.siteBlocked(site), current: current) { _ in } }
            try await Task.sleep(for: .milliseconds(50))
            task.cancel()
            do { _ = try await task.value; XCTFail("should throw") } catch { XCTAssertTrue(error is CancellationError) }
        }
    }

    func testDemoScenarios() async throws {
        let tunnel = DemoTunnel(delay: .zero)
        let engine = FixEngine(tunnel: tunnel, network: DemoNetwork(tunnel: tunnel, delay: .zero))
        try await tunnel.connect(to: .newYork)
        guard case .fixed(_, .losAngeles, _, _, _) = try await engine.fix(.siteBlocked(site), current: .newYork, progress: { _ in }) else { return XCTFail() }
        let bank = URL(string: "https://mybank.example")!
        guard case .notFixed = try await engine.fix(.siteBlocked(bank), current: .losAngeles, progress: { _ in }) else { return XCTFail() }
        try await tunnel.connect(to: .newYork)
        guard case .fixed = try await engine.fix(.slow, current: .newYork, progress: { _ in }) else { return XCTFail() }
        let hotel = try await engine.fix(.hotelWiFi, current: .newYork, progress: { _ in })
        XCTAssertEqual(hotel, .needsWiFiLogin)
        guard case .fixed = try await engine.fix(.hotelWiFi, current: nil, progress: { _ in }) else { return XCTFail() }
    }
}

final class SmallThingsTests: XCTestCase {
    func testPickerUsesLoadAndSkipsUnmeasured() {
        let s: ServerStatuses = ["us-nyc": .init(latencyMs: 36, load: 0.95), "us-lax": .init(latencyMs: 38, load: 0.1)]
        XCTAssertEqual(ServerPicker.ranked(s, among: Location.demo), [.losAngeles, .newYork])
        XCTAssertEqual(ServerPicker.ranked([:], among: Location.demo), [])
    }

    func testHelpInput() {
        func link(_ s: String) -> HelpInput { .problem(.siteBlocked(URL(string: s)!)) }
        XCTAssertEqual(HelpInput.parse("example.com"), link("https://example.com"))
        XCTAssertEqual(HelpInput.parse("Please open https://News.Example.co.uk/path?q=1!"), link("https://news.example.co.uk"))
        XCTAssertEqual(HelpInput.parse("bbc.com won't load, so slow"), link("https://bbc.com"))
        XCTAssertEqual(HelpInput.parse("it is really SLOW"), .problem(.slow))
        XCTAssertEqual(HelpInput.parse("VPN keeps disconnecting."), .problem(.drops))
        XCTAssertEqual(HelpInput.parse("hotel wifi"), .problem(.hotelWiFi))
        XCTAssertEqual(HelpInput.parse("a website is blocked"), .needsLink)
        XCTAssertEqual(HelpInput.parse("talk to a person"), .human)
        for s in ["", "  ", "hello...", "3.14", "a..b", "1.5 stars", "-x.com"] { XCTAssertEqual(HelpInput.parse(s), .unknown, s) }
    }

    func testPlanMathMatchesTheDesign() {
        let m = Decimal(string: "8.99")!, y = Decimal(string: "69.99")!
        XCTAssertEqual(PlanMath.perMonth(yearly: y), Decimal(string: "5.83"))
        XCTAssertEqual(PlanMath.savingPercent(monthly: m, yearly: y), 35)
        XCTAssertNil(PlanMath.savingPercent(monthly: 5, yearly: 60))
        XCTAssertNil(PlanMath.savingPercent(monthly: 0, yearly: 60))
    }

    func testReminder() {
        let now = Date(timeIntervalSince1970: 0), day = 86_400.0
        XCTAssertEqual(RenewalReminder.date(paymentOn: now + 365 * day, isTrial: false, now: now), now + 358 * day)
        XCTAssertEqual(RenewalReminder.date(paymentOn: now + 7 * day, isTrial: true, now: now), now + 5 * day)
        XCTAssertNil(RenewalReminder.date(paymentOn: now + 3 * day, isTrial: false, now: now))
    }

    func testSiteAnswers() {
        XCTAssertEqual(SiteCheck.from(status: 200), .opens)
        XCTAssertEqual(SiteCheck.from(status: 404), .opens)
        for s in [403, 429, 451] { XCTAssertEqual(SiteCheck.from(status: s), .blocked) }
        XCTAssertEqual(SiteCheck.from(status: 503), .down)
        XCTAssertEqual(SiteCheck.from(status: nil), .blocked)
        XCTAssertEqual(SiteCheck.from(status: nil, nameNotFound: true), .down)
    }

    func testOnDemandRules() {
        func rules(_ o: VPNOptions, on: Bool, here: String? = nil, reads: Bool = true) -> [OnDemandRule] {
            OnDemandRule.rules(o, wantsOn: on, offHere: here, canReadWiFi: reads)
        }
        XCTAssertEqual(rules(.init(), on: true), [.connectAlways])
        XCTAssertEqual(rules(.init(), on: false), [.connectOnWiFi, .ignoreRest])
        XCTAssertEqual(rules(.init(trustedWiFi: ["Home"]), on: false, here: "Cafe"), [.ignoreWiFi(["Home", "Cafe"]), .connectOnWiFi, .ignoreRest])
        XCTAssertEqual(rules(.init(autoReconnect: false, trustedWiFi: ["Home"]), on: true), [.ignoreWiFi(["Home"]), .connectOnWiFi, .ignoreRest])
        XCTAssertEqual(rules(.init(), on: false, reads: false), [], "must not come back on right after the user turned it off")
        XCTAssertEqual(rules(.init(publicWiFi: false), on: false), [])
        XCTAssertEqual(rules(.init(autoReconnect: false, publicWiFi: false), on: true), [])
    }

    func testWireGuardStatus() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(WireGuardStatus.answerAge("public_key=ab\nlast_handshake_time_sec=940\nlast_handshake_time_nsec=5\n", now: now), 60)
        XCTAssertNil(WireGuardStatus.answerAge("last_handshake_time_sec=0\n", now: now))
        XCTAssertNil(WireGuardStatus.answerAge(nil, now: now))
    }

    func testFirstAnswer() async {
        let quick = await firstAnswer(timeout: 5, fallback: 0) { done in done(1); done(2) }
        XCTAssertEqual(quick, 1)
        let silent = await firstAnswer(timeout: 0.05, fallback: 9) { _ in }
        XCTAssertEqual(silent, 9)
        let task = Task { await firstAnswer(timeout: 60, fallback: 7) { _ in } }
        task.cancel()
        let cancelled = await task.value
        XCTAssertEqual(cancelled, 7)
    }

    func testOldSettingsStillLoad() throws {
        let old = #"{"onboarded":true,"allowedVPN":true,"killSwitch":true,"locationID":"x"}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        XCTAssertTrue(s.onboarded && s.killSwitch && s.autoReconnect)
        XCTAssertEqual(s.trustedWiFi, [])
    }

    func testClock() {
        XCTAssertEqual(Clock.text(8076), "02:14:36")
        XCTAssertEqual(Clock.text(-5), "00:00:00")
        XCTAssertEqual(Clock.text(360_000), "100:00:00")
    }

    func testGlobe() {
        let la = GlobeProjection.routeUS.point(.losAngeles)!, ny = GlobeProjection.routeUS.point(.newYork)!
        XCTAssertLessThan(la.x, ny.x); XCTAssertGreaterThan(la.y, ny.y)
        XCTAssertNil(GlobeProjection.routeUS.point(.frankfurt))
        for l in [Location.london, .amsterdam, .frankfurt] { XCTAssertNotNil(GlobeProjection.routeEurope.point(l)) }
    }
}
