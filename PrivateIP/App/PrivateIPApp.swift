import CryptoKit
import PrivateIPCore
import SwiftUI

@main
struct PrivateIPApp: App {
    @State private var model: AppModel
    @State private var plan: PlanStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let plan = PlanStore()
        let model = Self.makeModel(plan)
        plan.onUpdate = { [weak model] in await model?.activate() }
        _plan = State(initialValue: plan)
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(plan)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await plan.start() }
                .task { await model.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.activate() } }
                }
        }
    }

    /// The real VPN when Config/App.xcconfig names a hub. Otherwise the demo, which says so on every screen.
    private static func makeModel(_ plan: PlanStore) -> AppModel {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "HubHost") as? String, !host.isEmpty, let hub = URL(string: "https://\(host)") else {
            let tunnel = DemoTunnel()
            return AppModel(tunnel: tunnel, network: DemoNetwork(tunnel: tunnel), backend: DemoBackend(), plan: plan, notifier: Reminders())
        }
        let account = DeviceAccount(
            api: HubAPI(base: hub), secrets: Keychain(), kind: "iPhone",
            newKey: {
                let key = Curve25519.KeyAgreement.PrivateKey()
                return (key.rawRepresentation, key.publicKey.rawRepresentation)
            },
            purchase: { await plan.ready(); return await plan.signedPurchase })
        return AppModel(tunnel: HubTunnel(account: account, system: SystemVPN(), cache: Keychain()),
                        network: RealNetwork(), backend: account, plan: plan, notifier: Reminders())
    }
}
