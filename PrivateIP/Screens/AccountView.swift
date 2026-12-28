import PrivateIPCore
import StoreKit
import SwiftUI

struct AccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlanStore.self) private var plan
    @State private var managing = false
    @State private var confirmsDelete = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Page(title: "Account", subtitle: "No email. No name.") {
                Card(padding: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Your plan").font(.app(15, .semibold)).foregroundStyle(Theme.secondary)
                        Text(plan.isActive ? "Active" : "No plan").font(.app(27, .semibold, relativeTo: .title)).foregroundStyle(.white)
                        Text("Linked to your Apple ID. No sign-in needed.").font(.app(15)).foregroundStyle(Theme.secondary)
                    }
                }
                if let entitlement = plan.entitlement, plan.isActive {
                    Card {
                        VStack(spacing: 0) {
                            InfoRow(icon: "creditcard", title: planTitle(entitlement), detail: renewal(entitlement))
                            RowDivider()
                            Toggle(isOn: $model.settings.renewalReminder) {
                                InfoRow(icon: "bell", title: "Renewal reminder", detail: entitlement.isTrial ? "2 days before you pay" : "7 days before")
                            }
                            .tint(Color(hex: 0xFFA36A))
                            RowDivider()
                            NavigationLink { DevicesView() } label: {
                                InfoRow(icon: "iphone", title: "Devices", detail: "Up to 5") { Chevron() }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button("Manage or cancel") { managing = true }.buttonStyle(GlassButtonStyle()).padding(.top, 6)
                } else {
                    Button("See the price") { model.cover = .paywall }.buttonStyle(PrimaryButtonStyle()).padding(.top, 6)
                }
                RestoreButton()
                Button(model.isDeleting ? "Deleting…" : "Delete my data") { confirmsDelete = true }.buttonStyle(LinkButtonStyle(color: Theme.bad)).disabled(model.isDeleting)
            }
        }
        .manageSubscriptionsSheet(isPresented: $managing)
        .onChange(of: managing) { _, open in
            if !open { Task { await plan.refreshEntitlement(); await model.updateReminder() } }
        }
        .confirmationDialog("Delete my data?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete my data", role: .destructive) { Task { await model.deleteMyData() } }
        } message: {
            Text("This deletes your devices, messages and settings from our server and this iPhone, and turns the VPN off. It does not cancel your plan. Use “Manage or cancel” for that.")
        }
    }

    private func planTitle(_ e: Entitlement) -> String {
        let name = e.productID == PlanStore.yearlyID ? "Yearly" : "Monthly"
        return plan.product.map { "\(name), \($0.displayPrice)" } ?? name
    }

    private func renewal(_ e: Entitlement) -> String {
        let day = e.expires.formatted(date: .abbreviated, time: .omitted)
        if !e.renews { return "Ends \(day)" }
        return e.isTrial ? "Free until \(day)" : "Renews \(day)"
    }
}

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var removing: DeviceInfo?

    var body: some View {
        Page(title: "Devices", subtitle: "Up to 5 on the same Apple ID.") {
            if model.hubFailed { Text("Couldn’t load your devices. Check your internet.").font(.app(15)).foregroundStyle(Theme.secondary) }
            if !model.devices.isEmpty { DeviceList(devices: model.devices) { removing = $0 } }
            Text("To add a device, install Private IP there and tap Restore purchase.")
                .font(.app(15)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
        }
        .navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
        .task { await model.loadDevices() }
        .refreshable { await model.loadDevices() }
        .confirmationDialog("Remove this device?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { device in
            Button("Remove", role: .destructive) { Task { await model.remove(device) } }
        } message: { _ in Text("Its VPN stops working.") }
    }
}

/// Shown when a sixth device tries to connect.
struct DeviceLimitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Page(title: "5 devices in use", subtitle: "Remove one to use this iPhone.") {
                DeviceList(devices: model.devices) { device in Task { await model.replace(device) } }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.cover = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct DeviceList: View {
    let devices: [DeviceInfo]
    let onRemove: (DeviceInfo) -> Void

    var body: some View {
        Card {
            VStack(spacing: 0) {
                ForEach(devices) { device in
                    if device != devices.first { RowDivider() }
                    InfoRow(icon: "iphone", title: device.current ? "This iPhone" : device.name,
                            detail: device.current ? "In use now" : "Added \(device.added)", filled: device.current) {
                        if !device.current { Button("Remove") { onRemove(device) }.font(.app(15, .semibold)).foregroundStyle(Theme.bad) }
                    }
                }
            }
        }
    }
}
