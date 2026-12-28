import PrivateIPCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var model = model
        Page(title: "Settings", subtitle: "Ready to use. No setup needed.") {
            Card {
                VStack(spacing: 0) {
                    toggle("shield", "Kill switch", "Blocks internet if VPN drops", $model.settings.killSwitch)
                    RowDivider()
                    toggle("arrow.clockwise", "Auto reconnect", "Comes back by itself", $model.settings.autoReconnect)
                    RowDivider()
                    toggle("wifi", "Public Wi-Fi", "Turns on by itself", $model.settings.publicWiFi)
                    if model.settings.publicWiFi {
                        RowDivider()
                        NavigationLink { TrustedWiFiView() } label: {
                            InfoRow(icon: "house", title: "Trusted Wi-Fi", detail: model.settings.trustedWiFi.isEmpty ? "None yet" : model.settings.trustedWiFi.joined(separator: ", ")) { Chevron() }
                        }
                        .buttonStyle(.plain)
                    }
                    RowDivider()
                    toggle("sparkles", "AI auto fix", "Slow speed and drops", $model.settings.aiAutoFix)
                }
            }
            if model.isDemo {
                Text("Demo. These four are saved, but do nothing until the real VPN is added.")
                    .font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            }
            Card {
                VStack(spacing: 0) {
                    InfoRow(icon: "slider.horizontal.3", title: "Connection type", detail: "Auto (WireGuard)")
                    RowDivider()
                    Button { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } } label: {
                        InfoRow(icon: "bell", title: "Notifications", detail: "Only important ones") { Chevron() }
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                    NavigationLink { YourDataView().navigationBarTitleDisplayMode(.inline) } label: {
                        InfoRow(icon: "key", title: "Your data", detail: "What we keep") { Chevron() }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ icon: String, _ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) { InfoRow(icon: icon, title: title, detail: detail) }.tint(Color(hex: 0xFFA36A))
    }
}

/// Wi-Fi where the VPN does not turn on by itself, like home.
struct TrustedWiFiView: View {
    @Environment(AppModel.self) private var model
    @State private var current: String?

    var body: some View {
        Page(title: "Trusted Wi-Fi", subtitle: "The VPN won’t turn on by itself here.") {
            if !model.settings.trustedWiFi.isEmpty {
                Card {
                    VStack(spacing: 0) {
                        ForEach(model.settings.trustedWiFi, id: \.self) { name in
                            if name != model.settings.trustedWiFi.first { RowDivider() }
                            InfoRow(icon: "wifi", title: name, detail: "Trusted") {
                                Button("Remove") { model.settings.trustedWiFi.removeAll { $0 == name } }.font(.app(15, .semibold)).foregroundStyle(Theme.bad)
                            }
                        }
                    }
                }
            }
            if let current, !model.settings.trustedWiFi.contains(current) {
                Button("Trust \(current)") { add(current) }.buttonStyle(GlassButtonStyle())
            }
            AIBar(placeholder: "Type a Wi-Fi name", showsSparkle: false) { add($0) }
            Text("The names stay on this iPhone.").font(.app(14)).foregroundStyle(Theme.secondary)
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { current = await WiFi.current().name }
    }

    private func add(_ text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, !model.settings.trustedWiFi.contains(name) { model.settings.trustedWiFi.append(name) }
    }
}
