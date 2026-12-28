import Foundation

public enum Problem: Hashable, Sendable {
    case siteBlocked(URL)
    case slow
    case drops
    case hotelWiFi
}

public struct FixStep: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case waiting, running, done, failed }
    public let id: Int
    public var title: String
    public var detail: String
    public var state: State
}

public struct ServerTest: Identifiable, Equatable, Sendable {
    public let location: Location
    public let works: Bool
    public let latencyMs: Int?
    public var id: String { location.id }
}

public enum FixOutcome: Equatable, Sendable {
    /// Only ever returned after a check passed on the server the user is now on.
    case fixed(title: String, server: Location, from: Location?, tests: [ServerTest], seconds: Int)
    case notFixed(title: String, reason: String, tests: [ServerTest])
    /// The user has to log in to the Wi-Fi first. The VPN is off so the page can open.
    case needsWiFiLogin
}

/// Runs the AI Help fixes. The rule: say "fixed" only after a real check.
public struct FixEngine: Sendable {
    public typealias Progress = @Sendable ([FixStep]) async -> Void

    let tunnel: any Tunnel
    let network: any NetworkChecker
    let now: @Sendable () -> Date

    public init(tunnel: any Tunnel, network: any NetworkChecker, now: @escaping @Sendable () -> Date = { Date() }) {
        self.tunnel = tunnel
        self.network = network
        self.now = now
    }

    /// `current` is the server the user is on, or nil if the VPN is off.
    /// Throws `CancellationError` if the user cancels. The caller then restores the old server.
    public func fix(_ problem: Problem, current: Location?, progress: @escaping Progress) async throws -> FixOutcome {
        let start = now()
        let outcome: FixOutcome
        switch problem {
        case .siteBlocked(let url): outcome = try await fixSite(url, current: current, start: start, progress: progress)
        case .slow: outcome = try await fixSlow(current: current, start: start, progress: progress)
        case .drops: outcome = try await fixDrops(current: current, start: start, progress: progress)
        case .hotelWiFi: outcome = try await fixHotel(current: current, start: start, progress: progress)
        }
        try Task.checkCancellation()
        return outcome
    }

    // MARK: Site blocked

    private func fixSite(_ url: URL, current: Location?, start: Date, progress: @escaping Progress) async throws -> FixOutcome {
        var steps = Steps(["Checking the site", "Testing other servers", "Check the site opens"], progress)
        await steps.run(0, "Opening it now")
        let fleet = await tunnel.measureServers()
        let ranked = fleet.ranked
        guard let first = current ?? ranked.first else { return await noServers(&steps, at: 0) }

        if current == nil {
            guard await connects(first) else { return await noServers(&steps, at: 0) }
        }
        try Task.checkCancellation()

        switch await network.check(site: url) {
        case .opens:
            await steps.finish(0, title: "Site opens in \(first.city)", "Nothing is blocked")
            await steps.finish(1, "Not needed")
            await steps.finish(2, "Checked")
            return .fixed(title: "Site opens", server: first, from: nil,
                          tests: [test(first, true, fleet)], seconds: seconds(since: start))
        case .down:
            await steps.fail(0, title: "Site is down", "It does not answer anyone")
            return .notFixed(title: "Site is down", reason: "The site itself is not working.\nChanging server will not help.", tests: [])
        case .blocked:
            await steps.finish(0, title: "Site is blocked in \(first.city)", "Found it")
        }

        var tests = [test(first, false, fleet)]
        let others = ranked.filter { $0 != first }
        let total = others.count + 1
        await steps.run(1, "1 of \(total) done")
        for location in others {
            try Task.checkCancellation()
            let works: Bool
            if await connects(location) {
                works = await network.check(site: url) == .opens
            } else {
                works = false
            }
            tests.append(test(location, works, fleet))
            await steps.run(1, "\(tests.count) of \(total) done")
        }

        // `ranked` is fastest first, so this is the fastest server that worked.
        for candidate in others where tests.contains(where: { $0.location == candidate && $0.works }) {
            try Task.checkCancellation()
            await steps.finish(1, "\(total) of \(total) done")
            await steps.run(2, "Opening it in \(candidate.city)")
            if await connects(candidate), await network.check(site: url) == .opens {
                await steps.finish(2, "It opens")
                return .fixed(title: "Site unblocked", server: candidate, from: first,
                              tests: ordered(tests, fleet), seconds: seconds(since: start))
            }
            tests = tests.map { $0.location == candidate ? ServerTest(location: candidate, works: false, latencyMs: $0.latencyMs) : $0 }
        }
        await steps.fail(1, "No server could open it")
        return .notFixed(title: "Still blocked", reason: "It didn’t open on any of our servers.\nWe won’t pretend it’s fixed.", tests: ordered(tests, fleet))
    }

    // MARK: Slow speed

    private func fixSlow(current: Location?, start: Date, progress: @escaping Progress) async throws -> FixOutcome {
        var steps = Steps(["Measuring your speed", "Finding a faster server", "Check it is faster"], progress)
        await steps.run(0, "Testing now")
        let before = current == nil ? nil : await tunnel.measureSpeedMbps()
        if current != nil, before == nil {
            // Without this number we could never honestly say "faster".
            await steps.fail(0, "Couldn’t measure it")
            return .notFixed(title: "Couldn’t test", reason: "We couldn’t measure your speed.\nCheck your internet and try again.", tests: [])
        }
        await steps.finish(0, before.map { "\(Int($0.rounded())) Mbps" } ?? "VPN is off")
        try Task.checkCancellation()

        await steps.run(1, "Testing servers")
        let fleet = await tunnel.measureServers()
        let candidates = fleet.ranked.filter { $0 != current }.prefix(3)
        guard !candidates.isEmpty else { return await noServers(&steps, at: 1) }

        for location in candidates {
            try Task.checkCancellation()
            await steps.finish(1, "Trying \(location.city)")
            await steps.run(2, "Testing \(location.city)")
            guard await connects(location), let after = await tunnel.measureSpeedMbps() else { continue }
            if let before, after <= before * 1.1 { continue }
            await steps.finish(2, "\(Int(after.rounded())) Mbps")
            return .fixed(title: before == nil ? "On a fast server" : "Faster now", server: location, from: current,
                          tests: allTests(fleet), seconds: seconds(since: start))
        }
        await steps.fail(2, "Not faster")
        return .notFixed(title: "Still slow", reason: "No server was faster.\nYour Wi-Fi or mobile signal may be the cause.", tests: [])
    }

    // MARK: Connection drops

    private func fixDrops(current: Location?, start: Date, progress: @escaping Progress) async throws -> FixOutcome {
        var steps = Steps(["Reconnecting", "Trying another server", "Check it stays connected"], progress)
        await steps.run(0, "One moment")
        let fleet = await tunnel.measureServers()
        let ranked = fleet.ranked
        guard let first = current ?? ranked.first else { return await noServers(&steps, at: 0) }

        await tunnel.disconnect()
        if await connects(first), await network.isStable() {
            await steps.finish(0, "Back on \(first.city)")
            await steps.finish(1, "Not needed")
            await steps.finish(2, "Stable")
            return .fixed(title: "Connection stable", server: first, from: nil, tests: [], seconds: seconds(since: start))
        }
        await steps.finish(0, "\(first.city) keeps dropping")

        for location in ranked where location != first {
            try Task.checkCancellation()
            await steps.run(1, "Trying \(location.city)")
            if await connects(location) {
                await steps.run(2, "Testing \(location.city)")
                if await network.isStable() {
                    await steps.finish(1, "Moved to \(location.city)")
                    await steps.finish(2, "Stable")
                    return .fixed(title: "Connection stable", server: location, from: first, tests: [], seconds: seconds(since: start))
                }
            }
        }
        await steps.fail(2, "Still dropping")
        return .notFixed(title: "Still dropping", reason: "Every server dropped.\nYour Wi-Fi or mobile signal may be the cause.", tests: [])
    }

    // MARK: Hotel Wi-Fi

    private func fixHotel(current: Location?, start: Date, progress: @escaping Progress) async throws -> FixOutcome {
        var steps = Steps(["Looking for a login page", "Reconnecting", "Check the VPN works"], progress)
        await steps.run(0, "Checking the Wi-Fi")
        // The VPN would hide the login page from this check.
        await tunnel.disconnect()
        if await network.needsWiFiLogin() {
            await steps.finish(0, "Found it")
            return .needsWiFiLogin
        }
        await steps.finish(0, "No login needed")
        try Task.checkCancellation()

        await steps.run(1, "Making a safe tunnel")
        var candidates = await tunnel.measureServers().ranked
        if let current { candidates.removeAll { $0 == current }; candidates.insert(current, at: 0) }
        for location in candidates {
            try Task.checkCancellation()
            guard await connects(location) else { continue }
            await steps.finish(1, location.city)
            await steps.run(2, "Testing")
            if await network.isStable() {
                await steps.finish(2, "Working")
                return .fixed(title: "You’re connected", server: location, from: nil, tests: [], seconds: seconds(since: start))
            }
        }
        await steps.fail(1, "Could not connect")
        return .notFixed(title: "Still not connecting", reason: "This Wi-Fi may block VPNs.\nTry mobile data instead.", tests: [])
    }

    // MARK: Helpers

    private func connects(_ location: Location) async -> Bool {
        do { try await tunnel.connect(to: location); return true } catch { return false }
    }

    private func noServers(_ steps: inout Steps, at index: Int) async -> FixOutcome {
        await steps.fail(index, "No server answered")
        return .notFixed(title: "Can’t reach us", reason: "None of our servers answered.\nCheck your internet and try again.", tests: [])
    }

    private func test(_ l: Location, _ works: Bool, _ fleet: Fleet) -> ServerTest {
        ServerTest(location: l, works: works, latencyMs: fleet.statuses[l.id]?.latencyMs)
    }

    private func allTests(_ fleet: Fleet) -> [ServerTest] {
        fleet.locations.map { test($0, fleet.statuses[$0.id] != nil, fleet) }
    }

    private func ordered(_ tests: [ServerTest], _ fleet: Fleet) -> [ServerTest] {
        fleet.locations.compactMap { l in tests.first { $0.location == l } }
    }

    private func seconds(since start: Date) -> Int {
        max(1, Int(now().timeIntervalSince(start).rounded()))
    }
}

/// The three-line progress list shown while fixing.
private struct Steps {
    private var steps: [FixStep]
    private let progress: FixEngine.Progress

    init(_ titles: [String], _ progress: @escaping FixEngine.Progress) {
        steps = titles.enumerated().map { FixStep(id: $0.offset, title: $0.element, detail: "Next", state: .waiting) }
        self.progress = progress
    }

    mutating func run(_ i: Int, _ detail: String) async { await set(i, .running, nil, detail) }
    mutating func finish(_ i: Int, title: String? = nil, _ detail: String) async { await set(i, .done, title, detail) }
    mutating func fail(_ i: Int, title: String? = nil, _ detail: String) async { await set(i, .failed, title, detail) }

    private mutating func set(_ i: Int, _ state: FixStep.State, _ title: String?, _ detail: String) async {
        steps[i].state = state
        steps[i].detail = detail
        if let title { steps[i].title = title }
        await progress(steps)
    }
}
