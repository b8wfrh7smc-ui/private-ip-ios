import Observation
import PrivateIPCore
import SwiftUI

enum Connection: Equatable {
    case off
    case connecting(Location)
    case on(Location, since: Date)
    case paused(until: Date, Location)
}

enum AppTab: Hashable { case home, locations, help, account }

/// Full-screen steps shown over the tabs.
enum Cover: String, Identifiable {
    case paywall, fix
    var id: String { rawValue }
}

enum FixState: Equatable {
    case running(Problem, [FixStep])
    case finished(Problem, FixOutcome)
}

struct SupportMessage: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

@MainActor @Observable
final class AppModel {
    // Swap these two for the real tunnel and checker once there are servers.
    private let tunnel: any Tunnel
    private let engine: FixEngine

    let plan = PlanStore()
    var settings = AppSettings.load() { didSet { settingsChanged(from: oldValue) } }

    private(set) var connection = Connection.off
    private(set) var statuses: ServerStatuses = [:]
    private(set) var speedMbps: Double?
    private(set) var fix: FixState?
    private(set) var messages: [SupportMessage] = []
    var tab = AppTab.home
    var cover: Cover?
    var alert: String?

    private var connectTask: Task<Void, Never>?
    private var fixTask: Task<Void, Never>?
    private var pauseTask: Task<Void, Never>?

    init() {
        let tunnel = DemoTunnel()
        self.tunnel = tunnel
        engine = FixEngine(tunnel: tunnel, network: DemoNetwork(tunnel: tunnel))
    }

    var isDemo: Bool { tunnel.isDemo }

    /// The server a tap on Connect will use.
    var target: Location {
        if let id = settings.locationID, let chosen = Location.all.first(where: { $0.id == id }) { return chosen }
        return ServerPicker.fastest(statuses) ?? .newYork
    }

    var isAutomatic: Bool { settings.locationID == nil }

    /// The server shown on Home.
    var shownLocation: Location {
        switch connection {
        case .off: target
        case .connecting(let l), .on(let l, _), .paused(_, let l): l
        }
    }

    func start() async {
        await plan.start()
        await refreshServers()
        await updateReminder()
    }

    func refreshServers() async { statuses = await tunnel.measureServers() }

    // MARK: Connect

    func toggleConnection() {
        switch connection {
        case .off, .paused: connect(to: target)
        case .connecting, .on: disconnect()
        }
    }

    func connect(to location: Location) {
        guard requirePlan() else { return }
        stopPause()
        connectTask?.cancel()
        connection = .connecting(location)
        speedMbps = nil
        connectTask = Task {
            do {
                try await tunnel.connect(to: location)
                try Task.checkCancellation()
                connection = .on(location, since: .now)
                let speed = await tunnel.measureSpeedMbps()
                if !Task.isCancelled { speedMbps = speed }
            } catch {
                guard !Task.isCancelled else { return }
                connection = .off
                alert = "Couldn’t connect to \(location.city). Try again or pick another city."
            }
        }
    }

    func disconnect() {
        stopPause()
        let running = connectTask
        connectTask = nil
        running?.cancel()
        connection = .off
        speedMbps = nil
        Task {
            await running?.value
            // The user may have tapped Connect again while the old attempt was stopping.
            if connection == .off { await tunnel.disconnect() }
        }
    }

    /// Pass nil to let the app pick the fastest city.
    func choose(_ location: Location?) {
        settings.locationID = location?.id
        switch connection {
        case .on(let now, _) where now != target: connect(to: target)
        case .connecting(let now) where now != target: connect(to: target)
        default: break
        }
    }

    // MARK: Pause

    func pause(minutes: Int = 5) {
        let location = shownLocation
        disconnect()
        let until = Date.now.addingTimeInterval(Double(minutes) * 60)
        connection = .paused(until: until, location)
        Task { await tunnel.disconnect() }
        pauseTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { resumeIfDue() }
        }
    }

    /// Also called when the app comes back, because timers stop while iOS has it suspended.
    func resumeIfDue() {
        if case .paused(let until, let location) = connection, until <= .now { connect(to: location) }
    }

    private func stopPause() {
        pauseTask?.cancel()
        pauseTask = nil
    }

    // MARK: AI Help

    /// Returns a hint to show if the text was not understood.
    func ask(_ text: String) -> String? {
        switch HelpInput.parse(text) {
        case .problem(let problem): startFix(problem); return nil
        case .needsLink: return "Paste the site’s link, like example.com."
        case .human: return "Tap “Talk to a human” below."
        case .unknown: return "Paste a link, or type slow, drops or hotel Wi-Fi."
        }
    }

    func startFix(_ problem: Problem) {
        guard requirePlan() else { return }
        stopPause()
        let previousFix = fixTask
        previousFix?.cancel()
        let interrupted = connectTask
        interrupted?.cancel()

        var before: Location?
        if case .on(let l, _) = connection { before = l } else { connection = .off }
        let current = before
        fix = .running(problem, [])
        cover = .fix

        fixTask = Task {
            await previousFix?.value
            await interrupted?.value
            do {
                let outcome = try await engine.fix(problem, current: current) { steps in
                    await self.show(steps, for: problem)
                }
                await finish(problem, outcome, before: current)
            } catch {
                // Cancelled: put the user back exactly where they were.
                await restore(current)
            }
        }
    }

    private func show(_ steps: [FixStep], for problem: Problem) {
        if case .running = fix, !Task.isCancelled { fix = .running(problem, steps) }
    }

    private func finish(_ problem: Problem, _ outcome: FixOutcome, before: Location?) async {
        switch outcome {
        case .fixed(_, let server, _, _, _):
            if server != before { settings.locationID = server.id }
            connection = .on(server, since: .now)
            speedMbps = await tunnel.measureSpeedMbps()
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
        if !ok { connection = .off; speedMbps = nil }
    }

    func closeFix() {
        fixTask?.cancel()
        fix = nil
        if cover == .fix { cover = nil }
    }

    // MARK: Support, plan and data

    func send(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { messages.append(SupportMessage(text: clean)) }
    }

    private func requirePlan() -> Bool {
        if plan.isActive && settings.allowedVPN { return true }
        cover = .paywall
        return false
    }

    func finishOnboarding(allowed: Bool) {
        if allowed { settings.allowedVPN = true }
        settings.onboarded = true
        if cover == .paywall { cover = nil }
        Task { await updateReminder() }
    }

    private func settingsChanged(from old: AppSettings) {
        settings.save()
        if old.renewalReminder != settings.renewalReminder { Task { await updateReminder() } }
    }

    func updateReminder() async {
        let allowed = await Reminders.update(settings.renewalReminder ? plan.entitlement : nil)
        if !allowed {
            settings.renewalReminder = false
            alert = "Turn on notifications for Private IP in iPhone Settings to get the reminder."
        }
    }

    func deleteMyData() {
        closeFix()
        disconnect()
        messages = []
        AppSettings.erase()
        settings = AppSettings()
        tab = .home
        Task { _ = await Reminders.update(nil) }
    }
}
