import PrivateIPCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var hint: String?

    var body: some View {
        NavigationStack {
            ZStack {
                GlobeBackground(image: isOn ? "earth_on" : "earth_off")
                OrbOnHorizon {
                    Button { model.toggleConnection() } label: { Orb(systemName: "power", lit: isLit, spinning: isConnecting) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isLit ? "Disconnect" : "Connect")
                }
                VStack(spacing: 14) {
                    status.padding(.top, 12)
                    if model.isDemo { DemoBadge() }
                    Spacer()
                    Button { model.tab = .locations } label: { locationCard }.buttonStyle(.plain)
                    if isConnecting {
                        Button("Cancel") { model.disconnect() }.buttonStyle(GlassButtonStyle())
                    } else {
                        AIBar(placeholder: "Ask AI to fix anything") { hint = model.ask($0) }
                        if let hint { Text(hint).font(.app(14)).foregroundStyle(Theme.secondary) }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .navigationTitle("Private IP").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { SettingsView() } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Settings")
                }
            }
            .animation(.easeInOut(duration: 0.4), value: model.connection)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var isOn: Bool { if case .on = model.connection { true } else { isConnecting } }
    private var isConnecting: Bool { if case .connecting = model.connection { true } else { false } }
    private var isLit: Bool { isOn }

    @ViewBuilder private var status: some View {
        switch model.connection {
        case .off: Heading(title: "Not protected", subtitle: "Tap to connect")
        case .connecting(let l): Heading(title: "Connecting", subtitle: l?.city ?? "Finding the fastest city")
        case .paused(let until, _): Heading(title: "Paused", subtitle: "Until \(until.formatted(date: .omitted, time: .shortened)). We’ll remind you.")
        case .on(_, let since):
            TimelineView(.periodic(from: since, by: 1)) { context in
                Heading(title: "Connected", subtitle: Clock.text(context.date.timeIntervalSince(since))).monospacedDigit()
            }
        }
    }

    private var locationCard: some View {
        let location = model.shownLocation
        return InfoRow(icon: "mappin.and.ellipse", title: location?.city ?? "Fastest city",
                       detail: isConnecting ? "Making a safe tunnel" : model.isAutomatic ? "Fastest for you" : location?.region.rawValue ?? "") {
            HStack(spacing: 12) {
                if let speed = model.speedMbps {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(Int(speed.rounded()))").font(.app(22, .semibold)).foregroundStyle(.white)
                        Text("Mbps").font(.app(14)).foregroundStyle(Theme.secondary)
                    }
                }
                Chevron()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).glass(Capsule())
    }
}
