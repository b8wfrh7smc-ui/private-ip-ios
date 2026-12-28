import PrivateIPCore
import StoreKit
import SwiftUI

enum AppLinks {
    /// Apple's standard licence. Replace if you write your own terms.
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// Required by Apple before release. The link stays hidden until this is set.
    static let privacyPolicy: URL? = nil
}

/// App Review 5.4: the data screen always comes before buying, restoring or using the VPN.
struct OnboardingView: View {
    private enum Step: Hashable { case data, price, allow }
    @Environment(AppModel.self) private var model
    @Environment(PlanStore.self) private var plan
    @State private var path: [Step] = []

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeView(onStart: { path = [.data] }, onRestored: { path = [.data] })
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .data:
                        YourDataView { path.append(plan.isActive ? .allow : .price) }
                    case .price:
                        PriceView(onClose: { Task { await model.finishOnboarding(allowed: false) } }, onPaid: { path = [.allow] })
                            .navigationBarBackButtonHidden()
                    case .allow:
                        AllowVPNView { await model.finishOnboarding(allowed: true) }.navigationBarBackButtonHidden()
                    }
                }
        }
    }
}

/// Price, then VPN permission. Shown when someone without a plan tries to connect.
struct PaywallFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(PlanStore.self) private var plan

    var body: some View {
        NavigationStack {
            if plan.isActive {
                AllowVPNView { await model.finishOnboarding(allowed: true) }
            } else {
                PriceView(onClose: { model.cover = nil }, onPaid: { if model.settings.allowedVPN { model.cover = nil; Task { await model.updateReminder() } } })
            }
        }
    }
}

struct WelcomeView: View {
    let onStart: () -> Void
    let onRestored: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            Heading(title: "Privacy that\njust works", subtitle: "One tap. \(model.locationsText).\nAI fixes problems for you.").padding(.top, 48)
            Spacer()
            Button("Get started", action: onStart).buttonStyle(PrimaryButtonStyle())
            RestoreButton(onRestored: onRestored)
        }
        .padding(.horizontal, 16)
        .background { GlobeBackground(image: "earth_europe") }
    }
}

struct RestoreButton: View {
    var title = "Restore purchase"
    var onRestored: () -> Void = {}
    @Environment(PlanStore.self) private var plan
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Button(title) {
            busy = true
            Task {
                defer { busy = false }
                do {
                    if try await plan.restore() { onRestored(); message = "Your plan is active." } else { message = "No plan was found for this Apple ID." }
                } catch StoreKitError.userCancelled {
                } catch { message = "Couldn’t reach the App Store. Try again." }
            }
        }
        .buttonStyle(LinkButtonStyle()).disabled(busy)
        .alert("Restore purchase", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}

struct YourDataView: View {
    /// Nil when opened from Settings, where there is nothing to agree to.
    var onAgree: (() -> Void)?

    var body: some View {
        Page(title: "Your data", subtitle: "Simple and clear.") {
            list("We never save", icon: "xmark", color: Theme.bad, ["Sites you visit", "Your IP address", "What you download"])
            list("We need these to run your plan", icon: "checkmark", color: Theme.good,
                 ["Your Apple purchase number", "If your plan is active", "A key for each device", "Messages you send to support"])
            Text("Used only to run your plan and answer you.\nLinks you give AI Help are checked, then forgotten.\nMessages are deleted after 90 days.\nWe never sell or share your data.")
                .font(.app(15)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                if let onAgree { Button("Agree and continue", action: onAgree).buttonStyle(PrimaryButtonStyle()) }
                if let url = AppLinks.privacyPolicy { Link("Privacy policy", destination: url).buttonStyle(LinkButtonStyle()) }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    private func list(_ title: String, icon: String, color: Color, _ items: [String]) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.app(15, .semibold)).foregroundStyle(Theme.secondary).padding(.bottom, 4)
                ForEach(items, id: \.self) { item in
                    if item != items.first { RowDivider() }
                    HStack(spacing: 14) {
                        Image(systemName: icon).foregroundStyle(color).frame(width: 22).accessibilityHidden(true)
                        Text(item).font(.app(17)).foregroundStyle(.white)
                    }
                    .frame(minHeight: 28)
                }
            }
        }
    }
}

struct PriceView: View {
    let onClose: () -> Void
    let onPaid: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(PlanStore.self) private var plan
    @State private var wantsYearly = true
    @State private var buying = false
    @State private var error: String?
    @State private var showsData = false

    private var selected: Product? { wantsYearly ? plan.yearly : plan.monthly }

    var body: some View {
        Page(title: "One honest price", subtitle: "It never goes up.") {
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(["AI fixes problems for you", model.locationsText, "5 devices, no traffic logs", "Real human support"], id: \.self) { line in
                        HStack(spacing: 14) {
                            Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityHidden(true)
                            Text(line).font(.app(17)).foregroundStyle(.white)
                        }
                    }
                }
            }
            if let yearly = plan.yearly, let monthly = plan.monthly {
                option(yearly: true, title: "Yearly", detail: yearlyDetail(yearly), price: yearly.displayPrice, unit: "a year",
                       badge: PlanMath.savingPercent(monthly: monthly.price, yearly: yearly.price).map { "Save \($0)%" })
                option(yearly: false, title: "Monthly", detail: "Cancel any time", price: monthly.displayPrice, unit: "a month", badge: nil)
                Button(buttonTitle, action: buy).buttonStyle(PrimaryButtonStyle()).disabled(buying).padding(.top, 10)
                Text(smallPrint).font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            } else if plan.loadFailed {
                Text("Couldn’t get prices from the App Store.").font(.app(16)).foregroundStyle(Theme.secondary).padding(.top, 20)
                Button("Try again") { Task { await plan.loadProducts() } }.buttonStyle(GlassButtonStyle())
            } else {
                ProgressView().tint(.white).padding(40)
            }
            HStack(spacing: 18) {
                RestoreButton(title: "Restore", onRestored: onPaid)
                Link("Terms", destination: AppLinks.terms).buttonStyle(LinkButtonStyle())
                Button("Privacy") { showsData = true }.buttonStyle(LinkButtonStyle())
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onClose) { Image(systemName: "xmark") }.accessibilityLabel("Close")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsData) { YourDataView() }
        .alert("Purchase", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func perMonth(_ yearly: Product) -> String {
        PlanMath.perMonth(yearly: yearly.price).formatted(yearly.priceFormatStyle)
    }

    private func yearlyDetail(_ yearly: Product) -> String {
        plan.trialDays.map { "\($0) days free, \(perMonth(yearly)) a month" } ?? "\(perMonth(yearly)) a month"
    }

    private var buttonTitle: String {
        if wantsYearly, let days = plan.trialDays { return "Start \(days) days free" }
        return wantsYearly ? "Start yearly" : "Start monthly"
    }

    private var smallPrint: String {
        guard let selected else { return "" }
        let price = "\(selected.displayPrice) a \(wantsYearly ? "year" : "month") until you cancel."
        if wantsYearly, let days = plan.trialDays { return "After \(days) days, \(price)\nWe remind you before you pay." }
        return wantsYearly ? "\(price)\nWe remind you before it renews." : price
    }

    private func option(yearly: Bool, title: String, detail: String, price: String, unit: String, badge: String?) -> some View {
        let isSelected = wantsYearly == yearly
        return Button { wantsYearly = yearly } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.app(20, .semibold)).foregroundStyle(.white)
                    Text(detail).font(.app(14)).foregroundStyle(Theme.secondary)
                    if let badge {
                        Text(badge).font(.app(13, .semibold)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 9).padding(.vertical, 4).background(Theme.accent, in: Capsule())
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(price).font(.app(25, .semibold, relativeTo: .title)).foregroundStyle(.white)
                    Text(unit).font(.app(14)).foregroundStyle(Theme.secondary)
                }
            }
            .padding(20).glass(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func buy() {
        guard let selected else { return }
        buying = true
        Task {
            defer { buying = false }
            do {
                switch try await plan.buy(selected) {
                case .active: onPaid()
                case .waitingForApproval: self.error = "Waiting for approval. Your plan starts as soon as it’s approved."
                case .cancelled: break
                }
            } catch { self.error = "The purchase didn’t go through. You were not charged." }
        }
    }
}

struct AllowVPNView: View {
    let onContinue: () async -> Void
    @State private var isAsking = false

    var body: some View {
        VStack(spacing: 0) {
            Heading(title: "One last step", subtitle: "Your iPhone will ask once.\nTap Allow.").padding(.top, 48)
            Spacer()
            Card {
                VStack(spacing: 0) {
                    InfoRow(icon: "shield", title: "Turns the VPN on", detail: "iPhone needs your OK")
                    RowDivider()
                    InfoRow(icon: "xmark", title: "Not used to track you", detail: "We never save your sites")
                }
            }
            Button("Continue") {
                isAsking = true
                Task { await onContinue(); isAsking = false }
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(isAsking).padding(.top, 50).padding(.bottom, 40)
        }
        .padding(.horizontal, 16)
        .background { OrbOnHorizon { Orb(systemName: "shield").accessibilityHidden(true) } }
        .background { GlobeBackground(image: "earth_on") }
    }
}

/// Puts the orb on the edge of the globe on every screen size.
struct OrbOnHorizon<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { geo in
            content.position(x: geo.size.width / 2, y: GlobeLayout(size: geo.size).homeHorizon)
        }
        .ignoresSafeArea()
    }
}
