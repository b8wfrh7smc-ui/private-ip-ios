import Foundation
import Observation

public struct Entitlement: Equatable, Sendable {
    public let productID: String
    public let expires: Date
    public let isTrial: Bool
    public let renews: Bool

    public init(productID: String, expires: Date, isTrial: Bool, renews: Bool) {
        self.productID = productID
        self.expires = expires
        self.isTrial = isTrial
        self.renews = renews
    }
}

/// The user's plan. In the app this is StoreKit.
@MainActor public protocol PlanSource: AnyObject {
    /// Nil when there is no active plan.
    var entitlement: Entitlement? { get }
    /// Returns once Apple has told us about the plan for the first time.
    func ready() async
    func refreshEntitlement() async
}

@MainActor public protocol Notifier {
    /// Sets the reminder before the next payment, or removes it. False if the user has notifications off.
    func renewal(_ entitlement: Entitlement?) async -> Bool
    /// iOS stops the app's timers in the background, so a notification brings the user back.
    func pauseEnds(_ date: Date?) async
}

public enum Connection: Equatable, Sendable {
    case off
    /// Nil while the app is still choosing a city.
    case connecting(Location?)
    case on(Location, since: Date)
    case paused(until: Date, Location?)
}

public enum AppTab: Hashable, Sendable { case home, locations, help, account }

/// Full-screen steps shown over the tabs.
public enum Cover: String, Identifiable, Sendable {
    case paywall, fix, deviceLimit
    public var id: String { rawValue }
}

public enum FixState: Equatable, Sendable {
    case running(Problem, [FixStep])
    case finished(Problem, FixOutcome)
}

@MainActor @Observable
public final class AppModel {
    @ObservationIgnored private let tunnel: any Tunnel
    @ObservationIgnored private let engine: FixEngine
    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private let plan: any PlanSource
    @ObservationIgnored private let notifier: any Notifier
    @ObservationIgnored private let store: UserDefaults

    public var settings: AppSettings { didSet { settingsChanged(from: oldValue) } }
    public private(set) var connection = Connection.off
    public private(set) var fleet = Fleet()
    public private(set) var speedMbps: Double?
    public private(set) var fix: FixState?
    public private(set) var messages: [SupportMessage] = []
    public private(set) var devices: [DeviceInfo] = []
    /// True while the devices or messages could not be loaded.
    public private(set) var hubFailed = false
    public private(set) var isDeleting = false
    public var tab = AppTab.home
    public var cover: Cover?
    public var alert: String?

    /// Only one thing changes the tunnel at a time. A new one stops the one before and waits for it.
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isBusy = false
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    public init(tunnel: any Tunnel, network: any NetworkChecker, backend: any Backend, plan: any PlanSource, notifier: any Notifier, store: UserDefaults = .standard) {
        self.tunnel = tunnel
        self.backend = backend
        self.plan = plan
        self.notifier = notifier
        self.store = store
        engine = FixEngine(tunnel: tunnel, network: network)
        settings = AppSettings.load(store)
    }

    public var isDemo: Bool { tunnel.isDemo }
    public var isAutomatic: Bool { chosen == nil }

    /// Nil if the user lets the app pick, or if the city they picked is gone.
    private var chosen: Location? { settings.locationID.flatMap { id in fleet.locations.first { $0.id == id } } }

    /// The server a tap on Connect will use. Nil until one has answered.
    public var target: Location? { chosen ?? fleet.ranked.first }

    /// The server shown on Home.
    public var shownLocation: Location? {
        switch connection {
        case .off: target
        case .connecting(let l), .paused(_, let l): l ?? target
        case .on(let l, _): l
        }
    }

    /// "Five fast locations", with the real number.
    public var locationsText: String {
        let count = fleet.locations.count
        guard count > 1 else { return "Fast locations" }
        let words = ["Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        return "\(count - 2 < words.count ? words[count - 2] : String(count)) fast locations"
    }

    // MARK: Start

    public func start() async {
        guard !started else { return }
        started = true
        let states = tunnel.states()
        Task { [weak self] in
            for await state in states { self?.follow(state) }
        }
        await tunnel.use(settings.vpn)
        // The VPN may already be on: the iPhone keeps it running without the app.
        if !isBusy { follow(await tunnel.state()) }
        await refreshServers()
        await plan.ready()
        await planChanged()
        await updateReminder()
    }

    /// The app came to the front.
    public func activate() async {
        guard started else { return }
        resumeIfDue()
        await plan.ready()
        await planChanged()
        if !isBusy { follow(await tunnel.state()) }
    }

    /// Takes over changes that the iPhone made by itself.
    private func follow(_ state: TunnelState) {
        guard !isBusy else { return }
        settle(state)
    }

    private func settle(_ state: TunnelState) {
        switch state {
        case .off:
            if case .paused = connection { return }
            connection = .off
            speedMbps = nil
        case .connecting(let location):
            if case .paused = connection { return }
            connection = .connecting(location ?? shownLocation)
        case .on(let location, let since):
            stopPause()
            if case .on(let old, _) = connection, old == location {} else { speedMbps = nil }
            connection = .on(location, since: since)
        }
    }

    /// Runs `work` after the operation before it has fully stopped. `work` gets a check that is true while nothing newer has started.
    private func run(_ work: @escaping @MainActor (_ isLatest: @escaping @MainActor () -> Bool) async -> Void) {
        let previous = operation
        previous?.cancel()
        generation += 1
        let mine = generation
        isBusy = true
        operation = Task {
            await previous?.value
            let isLatest: @MainActor () -> Bool = { self.generation == mine }
            if isLatest() { await work(isLatest) }
            guard isLatest() else { return }
            isBusy = false
            // Anything the iPhone changed in the meantime.
            let state = await tunnel.state()
            if isLatest() { settle(state) }
        }
    }

    /// For tests: waits until nothing is running.
    func idle() async {
        while let current = operation {
            await current.value
            if current == operation { return }
        }
    }

    public func refreshServers() async {
        let fresh = await tunnel.measureServers()
        // Keep the last list if we are offline for a moment.
        if !fresh.locations.isEmpty || fleet.locations.isEmpty { fleet = fresh }
    }

    // MARK: Connect

    public func toggleConnection() {
        switch connection {
        case .off, .paused: connect()
        case .connecting, .on: disconnect()
        }
    }

    /// Without a location, uses the chosen city or the fastest one.
    public func connect(to wanted: Location? = nil) {
        guard settings.allowedVPN else { cover = .paywall; return }
        stopPause()
        connection = .connecting(wanted ?? target)
        speedMbps = nil
        run { [self] isLatest in
            do {
                guard await hasPlan() else {
                    guard isLatest() else { return }
                    await tunnel.disconnect()
                    connection = .off
                    cover = .paywall
                    return
                }
                if wanted == nil, target == nil { await refreshServers() }
                try Task.checkCancellation()
                guard let location = wanted ?? target else { throw TunnelError.unreachable }
                connection = .connecting(location)
                try await tunnel.connect(to: location)
                try Task.checkCancellation()
                connection = .on(location, since: .now)
                await afterConnecting(location)
            } catch {
                guard isLatest(), !Task.isCancelled else { return }
                await tunnel.disconnect()
                connection = .off
                explain(error, city: (wanted ?? target)?.city)
            }
        }
    }

    /// Measures the speed. With AI auto fix on, looks for a better server if it is very slow.
    private func afterConnecting(_ location: Location) async {
        guard await !tunnel.isMetered(), !Task.isCancelled else { return }
        let speed = await tunnel.measureSpeedMbps()
        guard !Task.isCancelled else { return }
        speedMbps = speed
        guard let speed, speed < 5, settings.aiAutoFix, isAutomatic else { return }
        do {
            let outcome = try await engine.fix(.slow, current: location) { _ in }
            if case .fixed(_, let server, _, _, _) = outcome {
                connection = .on(server, since: .now)
                let faster = await tunnel.measureSpeedMbps()
                if !Task.isCancelled { speedMbps = faster }
            } else {
                try await tunnel.connect(to: location)
            }
        } catch {
            // A newer action took over, or the old server is gone. `run` then shows the real state.
        }
    }

    private func hasPlan() async -> Bool {
        await plan.ready()
        await plan.refreshEntitlement()
        return plan.entitlement != nil
    }

    private func explain(_ error: Error, city: String?) {
        switch error as? TunnelError {
        case .noPlan: alert = "The App Store hasn’t confirmed your plan yet. Tap Restore purchase in Account, then try again."
        case .notAllowed: alert = "Your iPhone needs your OK for the VPN. Tap Connect again, then Allow."
        case .tooManyDevices(let list):
            devices = list
            cover = .deviceLimit
        default: alert = "Couldn’t connect\(city.map { " to \($0)" } ?? ""). The VPN is off. Try again or pick another city."
        }
    }

    public func disconnect() {
        stopPause()
        connection = .off
        speedMbps = nil
        run { [self] _ in await tunnel.disconnect() }
    }

    /// Pass nil to let the app pick the fastest city.
    public func choose(_ location: Location?) {
        settings.locationID = location?.id
        guard let target else { return }
        switch connection {
        case .on(let now, _) where now != target: connect(to: target)
        case .connecting(let now) where now != target: connect(to: target)
        default: break
        }
    }

    // MARK: Pause

    public func pause(minutes: Int = 5) {
        let location = shownLocation
        disconnect()
        let until = Date.now.addingTimeInterval(Double(minutes) * 60)
        connection = .paused(until: until, location)
        pauseTask = Task {
            await notifier.pauseEnds(until)
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { resumeIfDue() }
        }
    }

    private func resumeIfDue() {
        if case .paused(let until, let location) = connection, until <= .now { connect(to: location) }
    }

    private func stopPause() {
        guard let running = pauseTask else { return }
        running.cancel()
        pauseTask = nil
        Task { await running.value; if pauseTask == nil { await notifier.pauseEnds(nil) } }
    }

    // MARK: AI Help

    /// Returns a hint to show if the text was not understood.
    public func ask(_ text: String) -> String? {
        switch HelpInput.parse(text) {
        case .problem(let problem): startFix(problem); return nil
        case .needsLink: return "Paste the site’s link, like example.com."
        case .human: return "Tap “Talk to a human” below."
        case .unknown: return "Paste a link, or type slow, drops or hotel Wi-Fi."
        }
    }

    public func startFix(_ problem: Problem) {
        guard settings.allowedVPN else { cover = .paywall; return }
        stopPause()
        var current: Location?
        if case .on(let l, _) = connection { current = l } else { connection = .off }
        let before = current
        // After a Wi-Fi login the VPN is off, but the city the user picked still comes first.
        let start = problem == .hotelWiFi ? before ?? chosen : before
        fix = .running(problem, [])
        cover = .fix

        run { [self] isLatest in
            guard await hasPlan() else {
                guard isLatest() else { return }
                fix = nil
                cover = .paywall
                await restore(before)
                return
            }
            do {
                let outcome = try await engine.fix(problem, current: start) { steps in await self.show(steps, for: problem) }
                await finish(problem, outcome, before: before)
            } catch {
                // Cancelled: put the user back exactly where they were, unless something newer decides that now.
                if isLatest() { await restore(before) }
            }
        }
    }

    private func show(_ steps: [FixStep], for problem: Problem) {
        if case .running = fix, !Task.isCancelled { fix = .running(problem, steps) }
    }

    private func finish(_ problem: Problem, _ outcome: FixOutcome, before: Location?) async {
        switch outcome {
        case .fixed(_, let server, let from, _, _):
            // Only keep the new city if the old one failed. Otherwise "fastest" stays "fastest".
            if from != nil, from != server { settings.locationID = server.id }
            connection = .on(server, since: .now)
            let speed = await tunnel.isMetered() ? nil : await tunnel.measureSpeedMbps()
            if !Task.isCancelled { speedMbps = speed }
        case .needsWiFiLogin:
            connection = .off
            speedMbps = nil
        case .notFixed:
            await restore(before)
        }
        if !Task.isCancelled { fix = .finished(problem, outcome) }
    }

    private func restore(_ location: Location?) async {
        guard let location else {
            await tunnel.disconnect()
            connection = .off
            return
        }
        // Runs in its own task because this one may already be cancelled.
        let ok = await Task { [tunnel] in (try? await tunnel.connect(to: location)) != nil }.value
        if !ok {
            await tunnel.disconnect()
            connection = .off
            speedMbps = nil
            alert = "Couldn’t go back to \(location.city). The VPN is off."
        }
    }

    public func closeFix() {
        if case .running = fix { operation?.cancel() }
        fix = nil
        if cover == .fix { cover = nil }
    }

    // MARK: Plan

    /// Turns the VPN off when a plan has ended. The servers refuse it anyway, and then nothing would load.
    private func planChanged() async {
        await plan.refreshEntitlement()
        guard plan.entitlement == nil else {
            await backend.planChanged()
            return
        }
        switch connection {
        case .off: break
        case .connecting, .on, .paused:
            guard !isBusy else { return }
            disconnect()
            alert = "Your plan has ended, so the VPN is off."
        }
    }

    /// Called at the end of onboarding. `allowed` is false if the user closed the price screen.
    public func finishOnboarding(allowed: Bool) async {
        if allowed {
            guard await tunnel.askPermission() else {
                alert = "Tap Allow so Private IP can turn the VPN on."
                return
            }
            settings.allowedVPN = true
        }
        settings.onboarded = true
        if cover == .paywall { cover = nil }
        await updateReminder()
    }

    private func settingsChanged(from old: AppSettings) {
        settings.save(store)
        if old.renewalReminder != settings.renewalReminder { Task { await updateReminder() } }
        guard old.vpn != settings.vpn else { return }
        let options = settings.vpn
        Task { await tunnel.use(options) }
        // The iPhone only reads the kill switch when the VPN starts.
        if old.killSwitch != settings.killSwitch, case .on(let location, _) = connection { connect(to: location) }
    }

    public func updateReminder() async {
        let allowed = await notifier.renewal(settings.renewalReminder ? plan.entitlement : nil)
        if !allowed {
            settings.renewalReminder = false
            alert = "Turn on notifications for Private IP in iPhone Settings to get the reminder."
        }
    }

    // MARK: Support, devices and data

    public func loadMessages() async { await load { self.messages = try await self.backend.messages() } }
    public func loadDevices() async { await load { self.devices = try await self.backend.devices() } }

    private func load(_ work: () async throws -> Void) async {
        do { try await work(); hubFailed = false } catch { if !Task.isCancelled { hubFailed = true } }
    }

    /// False if it was not sent, so the text can stay in the box.
    public func send(_ text: String) async -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }
        do { try await backend.send(clean) } catch {
            alert = error as? HubError == .noPlan ? "Messages open once you have a plan." : "Your message wasn’t sent. Check your internet and try again."
            return false
        }
        await loadMessages()
        return true
    }

    public func remove(_ device: DeviceInfo) async {
        do { try await backend.remove(device: device.id) } catch { alert = "Couldn’t remove it. Check your internet and try again." }
        await loadDevices()
    }

    /// Too many devices: this iPhone takes the place of another one.
    public func replace(_ device: DeviceInfo) async {
        do {
            try await backend.replace(device: device.id)
            cover = nil
            connect()
        } catch { alert = "Couldn’t remove it. Check your internet and try again." }
    }

    /// Server first. If that fails nothing is lost and the user can try again.
    public func deleteMyData() async {
        guard !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        do { try await backend.deleteEverything() } catch {
            alert = "Nothing was deleted. We couldn’t reach our server. Check your internet and try again."
            return
        }
        closeFix()
        disconnect()
        await operation?.value
        await tunnel.remove()
        messages = []
        devices = []
        settings = AppSettings()
        AppSettings.erase(store)
        tab = .home
        _ = await notifier.renewal(nil)
    }
}
