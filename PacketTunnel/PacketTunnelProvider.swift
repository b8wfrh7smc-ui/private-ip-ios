import NetworkExtension
import PrivateIPCore
import UserNotifications
import WireGuardKit

/// Runs outside the app and carries all traffic. It writes no logs.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private lazy var tunnel = LiveTunnel(self)

    override func startTunnel(options: [String: NSObject]?) async throws {
        let data = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["config"] as? Data
        guard let config = TunnelConfig(data: data) else { throw NEVPNError(.configurationInvalid) }
        // The app wants exactly this server, or a clear no. When the iPhone starts us by itself, any server will do.
        guard await tunnel.start(config, onlyFirst: options?["app"] != nil) else { throw NEVPNError(.connectionFailed) }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async { await tunnel.stop() }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        guard let request = try? JSONDecoder().decode(ProviderRequest.self, from: messageData) else { return nil }
        return try? JSONEncoder().encode(await tunnel.answer(request))
    }
}

private actor LiveTunnel {
    private unowned let provider: PacketTunnelProvider
    private let adapter: WireGuardAdapter
    private var config: TunnelConfig?
    private var current: TunnelConfig.Server?
    private var since = Date()
    private var isStarted = false
    private var watch: Task<Void, Never>?
    private var warned = false
    /// Goes up with every change of server, so an older attempt knows it lost.
    private var attempt = 0

    init(_ provider: PacketTunnelProvider) {
        self.provider = provider
        // WireGuard's messages can hold addresses, so they are thrown away.
        adapter = WireGuardAdapter(with: provider) { _, _ in }
    }

    func start(_ config: TunnelConfig, onlyFirst: Bool) async -> Bool {
        self.config = config
        for server in onlyFirst ? Array(config.servers.prefix(1)) : config.servers where await use(server) {
            startWatching()
            return true
        }
        await stop()
        return false
    }

    func stop() async {
        watch?.cancel()
        watch = nil
        attempt += 1
        guard isStarted else { return }
        isStarted = false
        await withCheckedContinuation { done in adapter.stop { _ in done.resume() } }
    }

    func answer(_ request: ProviderRequest) async -> ProviderReply {
        switch request {
        case .status: break
        case .delays(let hosts): return .delays(await Probe.delays(hosts, outsideVPN: false)) // our own traffic is never tunnelled
        case .use(let new):
            watch?.cancel()
            let (oldConfig, oldServer) = (config, current)
            config = new
            let mine = attempt + 1
            guard await use(new.servers[0]) else {
                guard attempt == mine else { return .failed } // something newer decides now
                // Back to the server that worked.
                config = oldConfig
                if let oldServer { _ = await use(oldServer) }
                startWatching()
                return .failed
            }
            startWatching()
        }
        return current.map { .on($0.location, since: since) } ?? .failed
    }

    /// True once the server has really answered.
    private func use(_ server: TunnelConfig.Server) async -> Bool {
        attempt += 1
        let mine = attempt
        guard let settings = settings(for: server) else { return false }
        let error: WireGuardAdapterError? = await withCheckedContinuation { done in
            if isStarted { adapter.update(tunnelConfiguration: settings) { done.resume(returning: $0) } }
            else { adapter.start(tunnelConfiguration: settings) { done.resume(returning: $0) } }
        }
        guard error == nil else { return false }
        isStarted = true
        guard attempt == mine else { return false }
        for _ in 0..<48 { // 12 seconds. WireGuard tries again after 5.
            let hasAnswer = await answerAge() != nil
            guard attempt == mine else { return false }
            if hasAnswer {
                (current, since, warned) = (server, Date(), false)
                return true
            }
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return false }
        }
        return false
    }

    private func answerAge() async -> TimeInterval? {
        WireGuardStatus.answerAge(await withCheckedContinuation { done in adapter.getRuntimeConfiguration { done.resume(returning: $0) } })
    }

    // MARK: Moving away from a dead server

    private func startWatching() {
        watch?.cancel()
        watch = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(30))) != nil { await self?.checkServer() }
        }
    }

    private func checkServer() async {
        // No answer because the iPhone itself is offline is not the server's fault.
        guard provider.defaultPath?.status == .satisfied, let config, let old = current else { return }
        if let age = await answerAge(), age < WireGuardStatus.lost { return }
        provider.reasserting = true
        defer { provider.reasserting = false }
        // The others first, then the old one again.
        for server in config.servers.filter({ $0 != old }) + [old] {
            if Task.isCancelled { return }
            if await use(server) { return }
        }
        await warn()
        // With the kill switch, stay up and keep trying: traffic must not get out. Without it, let the internet work again.
        if !config.killSwitch { provider.cancelTunnelWithError(NEVPNError(.connectionFailed)) }
    }

    private func warn() async {
        guard !warned else { return }
        warned = true
        let content = UNMutableNotificationContent()
        content.title = "The VPN lost its connection"
        content.body = config?.killSwitch == true ? "The kill switch is blocking your internet. Open Private IP." : "You’re not protected right now. Open Private IP."
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "lost", content: content, trigger: nil))
    }

    // MARK: Settings

    private func settings(for server: TunnelConfig.Server) -> TunnelConfiguration? {
        guard let config, let key = Keychain().get(DeviceAccount.privateKeyName).flatMap(PrivateKey.init(rawValue:)),
              let peerKey = PublicKey(base64Key: server.publicKey),
              let endpoint = Endpoint(from: "\(server.host):\(server.port)"),
              let v4 = IPAddressRange(from: config.ipv4 + "/32"), let v6 = IPAddressRange(from: config.ipv6 + "/128"),
              let dns = DNSServer(from: TunnelConfig.dns),
              let all4 = IPAddressRange(from: "0.0.0.0/0"), let all6 = IPAddressRange(from: "::/0") else { return nil }
        var interface = InterfaceConfiguration(privateKey: key)
        interface.addresses = [v4, v6]
        interface.dns = [dns]
        interface.mtu = 1280 // fits every mobile network
        var peer = PeerConfiguration(publicKey: peerKey)
        peer.endpoint = endpoint
        peer.allowedIPs = [all4, all6]
        peer.persistentKeepAlive = 25
        return TunnelConfiguration(name: "Private IP", interface: interface, peers: [peer])
    }
}
