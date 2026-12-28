import PrivateIPCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.settings.onboarded { tabs } else { OnboardingView() }
        }
        .fullScreenCover(item: $model.cover) { cover in
            switch cover {
            case .paywall: PaywallFlow()
            case .fix: FixView()
            case .deviceLimit: DeviceLimitView()
            }
        }
        .alert("Private IP", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }

    private var tabs: some View {
        @Bindable var model = model
        return TabView(selection: $model.tab) {
            HomeView().tabItem { Label("Home", systemImage: "house") }.tag(AppTab.home)
            LocationsView().tabItem { Label("Locations", systemImage: "mappin.and.ellipse") }.tag(AppTab.locations)
            HelpView().tabItem { Label("AI Help", systemImage: "sparkles") }.tag(AppTab.help)
            AccountView().tabItem { Label("Account", systemImage: "person") }.tag(AppTab.account)
        }
    }
}
