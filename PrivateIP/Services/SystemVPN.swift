import Network
import NetworkExtension
import PrivateIPCore

/// The VPN in the iPhone's own settings.
@MainActor
final class SystemVPN: VPNSystem {
    private var manager: NETunnelProviderManager?
    private var wantsOn = false
    /// The Wi-Fi the user turned the VPN off on. Stays on this iPhone.
    private var offHere: String? {
        get { UserDefaults.standard.string(forKey: "offHere") }
        set { UserDefaults.standard.set(newValue, forKey: "offHere") }
    }

    private func load() async -> NETunnelProviderManager? {
        if manager == nil, let found = try? await NETunnelProviderManager.loadAllFromPreferences().first {
            manager = found
            wantsOn = found.connection.status.isOn
        }
        return manager
    }

    func askPermission() async -> Bool {
        if await load() != nil { return true }
        let new = NETunnelProviderManager()
        let settings = NETunnelProviderProtocol()
        settings.providerBundleIdentifier = Bundle.main.bundleIdentifier.map { $0 + ".tunnel" }
        settings.serverAddress = "Private IP"
        new.protocolConfiguration = settings
        new.localizedDescription = "Private IP"
        new.isEnabled = true
        guard await save(new) else { return false }
        manager = new
        return true
    }

    /// iOS wants a fresh load after every save, or the next start fails.
    private func save(_ manager: NETunnelProviderManager) async -> Bool {
        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            return true
        } catch { return false }
    }

    // MARK: On and off

    func start(_ config: TunnelConfig, _ options: VPNOptions) async throws {
        guard await askPermission(), let manager, let settings = manager.protocolConfiguration as? NETunnelProviderProtocol else { throw TunnelError.notAllowed }
        wantsOn = true
        offHere = nil

        if manager.connection.status == .connected, settings.includeAllNetworks == options.killSwitch {
            // Change server inside the running tunnel, so nothing leaks in between.
            guard case .on = await ask(.use(config), timeout: 15) else { throw TunnelError.unreachable }
            settings.providerConfiguration = ["config": config.data]
            await setRules(manager, options)
            guard await save(manager) else { throw TunnelError.unreachable }
            return
        }

        // The iPhone must not start the VPN by itself while we do.
        manager.isOnDemandEnabled = false
        settings.providerConfiguration = ["config": config.data]
        settings.includeAllNetworks = options.killSwitch
        settings.excludeLocalNetworks = true
        manager.isEnabled = true
        guard await save(manager) else { throw TunnelError.notAllowed }
        if manager.connection.status.isOn {
            manager.connection.stopVPNTunnel()
            await waitUntilOff(manager)
        }
        do {
            try manager.connection.startVPNTunnel(options: ["app": NSNumber(value: true)])
            try await waitUntilOn(manager)
        } catch {
            manager.connection.stopVPNTunnel()
            await waitUntilOff(manager)
            throw error is CancellationError ? error : TunnelError.unreachable
        }
        await setRules(manager, options)
        _ = await save(manager)
    }

    func stop(_ options: VPNOptions) async {
        guard let manager = await load() else { return }
        wantsOn = false
        let wifi = await WiFi.current()
        offHere = wifi.name
        await setRules(manager, options)
        if await !save(manager) {
            // Could not change the rules. Better no automatic start than one the user did not want.
            manager.isOnDemandEnabled = false
            _ = await save(manager)
        }
        manager.connection.stopVPNTunnel()
        await waitUntilOff(manager)
    }

    func apply(_ options: VPNOptions) async {
        guard let manager = await load(), let settings = manager.protocolConfiguration as? NETunnelProviderProtocol else { return }
        // While the VPN is on, `start` changes the kill switch, because that needs a restart.
        if !manager.connection.status.isOn, var config = config {
            config.killSwitch = options.killSwitch
            settings.providerConfiguration = ["config": config.data]
            settings.includeAllNetworks = options.killSwitch
        }
        await setRules(manager, options)
        _ = await save(manager)
    }

    func remove() async {
        guard let manager = await load() else { return }
        try? await manager.removeFromPreferences()
        self.manager = nil
        wantsOn = false
        offHere = nil
    }

    private func setRules(_ manager: NETunnelProviderManager, _ options: VPNOptions) async {
        let wifi = await WiFi.current()
        let rules = config == nil ? [] : OnDemandRule.rules(options, wantsOn: wantsOn, offHere: offHere, canReadWiFi: !wifi.isWiFi || wifi.name != nil)
        manager.onDemandRules = rules.map { rule in
            let result: NEOnDemandRule
            switch rule {
            case .connectAlways:
                result = NEOnDemandRuleConnect()
                result.interfaceTypeMatch = .any
            case .connectOnWiFi:
                result = NEOnDemandRuleConnect()
                result.interfaceTypeMatch = .wiFi
            case .ignoreWiFi(let names):
                result = NEOnDemandRuleIgnore()
                result.interfaceTypeMatch = .wiFi
                result.ssidMatch = names
            case .ignoreRest:
                result = NEOnDemandRuleIgnore()
                result.interfaceTypeMatch = .any
            }
            return result
        }
        manager.isOnDemandEnabled = !rules.isEmpty
    }

    private func waitUntilOn(_ manager: NETunnelProviderManager) async throws {
        let start = ContinuousClock.now
        var began = false
        while ContinuousClock.now - start < .seconds(25) {
            try Task.checkCancellation()
            switch manager.connection.status {
            case .connected: return
            case .connecting, .reasserting: began = true
            default: if began || ContinuousClock.now - start > .seconds(3) { throw TunnelError.unreachable }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TunnelError.unreachable
    }

    private func waitUntilOff(_ manager: NETunnelProviderManager) async {
        for _ in 0..<50 where manager.connection.status.isOn || manager.connection.status == .disconnecting {
            // Not cancelled together with the caller: the old tunnel has to be gone first.
            await Task { try? await Task.sleep(for: .milliseconds(100)) }.value
        }
    }

    // MARK: State

    private var config: TunnelConfig? {
        TunnelConfig(data: (manager?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["config"] as? Data)
    }

    func state() async -> TunnelState {
        guard let manager = await load() else { return .off }
        switch manager.connection.status {
        case .connected:
            // Only the extension knows if it moved to another server.
            if case .on(let location, let since) = await ask(.status, timeout: 2) { return .on(location, since: since) }
            return config.map { .on($0.servers[0].location, since: manager.connection.connectedDate ?? .now) } ?? .off
        case .connecting, .reasserting: return .connecting(config?.servers.first?.location)
        default: return .off
        }
    }

    nonisolated func states() -> AsyncStream<TunnelState> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .NEVPNStatusDidChange).map({ _ in () }) {
                    guard let self else { return }
                    continuation.yield(await self.state())
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func ask(_ request: ProviderRequest, timeout: Double) async -> ProviderReply {
        guard let session = manager?.connection as? NETunnelProviderSession, let data = try? JSONEncoder().encode(request) else { return .failed }
        return await firstAnswer(timeout: timeout, fallback: .failed) { done in
            do {
                try session.sendProviderMessage(data) { reply in
                    done(reply.flatMap { try? JSONDecoder().decode(ProviderReply.self, from: $0) } ?? .failed)
                }
            } catch { done(.failed) }
        }
    }

    // MARK: Measuring

    func delays(_ hosts: [String: String]) async -> [String: Int] {
        if await load()?.connection.status == .connected {
            if case .delays(let result) = await ask(.delays(hosts), timeout: 9) { return result }
            return [:]
        }
        return await Probe.delays(hosts, outsideVPN: false)
    }

    func speedMbps() async -> Double? {
        guard await load()?.connection.status == .connected else { return nil }
        return await Probe.speedMbps()
    }

    func isMetered() async -> Bool { await WiFi.current().isMetered }
}

private extension NEVPNStatus {
    var isOn: Bool { self == .connected || self == .connecting || self == .reasserting }
}

/// The network the iPhone is on now.
struct WiFi {
    let isWiFi: Bool
    /// Nil on mobile data, or if iOS does not tell us. Needs the "Access Wi-Fi Information" capability.
    let name: String?
    let isMetered: Bool

    static func current() async -> WiFi {
        var updates = NWPathMonitor().makeAsyncIterator()
        let path = await updates.next()
        // With the VPN on, the tunnel is the main interface and the Wi-Fi is listed behind it.
        let isWiFi = path?.availableInterfaces.contains { $0.type == .wifi } ?? false
        let name = isWiFi ? await NEHotspotNetwork.fetchCurrent()?.ssid : nil
        return WiFi(isWiFi: isWiFi, name: name, isMetered: path.map { $0.isExpensive || $0.isConstrained } ?? true)
    }
}
