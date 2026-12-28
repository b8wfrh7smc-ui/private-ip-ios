import PrivateIPCore
import SwiftUI

struct LocationsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: "Locations", subtitle: "All real. No fake servers.") {
            if model.isDemo { DemoBadge() }
            ForEach(Region.allCases, id: \.self) { region in
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(region.rawValue).font(.app(15, .semibold)).foregroundStyle(Theme.secondary).padding(.leading, 8).padding(.vertical, 6)
                        ForEach(Location.all.filter { $0.region == region }) { row($0) }
                    }
                }
            }
            Button {
                model.choose(nil)
            } label: {
                Label(model.isAutomatic ? "AI picks the fastest one for you" : "Let AI pick the fastest one", systemImage: model.isAutomatic ? "checkmark" : "sparkles")
            }
            .buttonStyle(LinkButtonStyle()).disabled(model.isAutomatic).padding(.top, 8)
        }
        .task { await model.refreshServers() }
        .refreshable { await model.refreshServers() }
    }

    private func row(_ location: Location) -> some View {
        let isChosen = model.shownLocation == location
        let status = model.statuses[location.id]
        return Button { model.choose(location) } label: {
            InfoRow(icon: isChosen ? "checkmark" : "mappin.and.ellipse", title: location.city,
                    detail: status.map { "\($0.latencyMs) ms" } ?? "No answer", filled: isChosen) {
                if let status {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("\(Int((status.load * 100).rounded()))% busy").font(.app(14)).foregroundStyle(Theme.secondary)
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.16))
                            Capsule().fill(isChosen ? Theme.accent : Theme.load).frame(width: 92 * status.load)
                        }
                        .frame(width: 92, height: 6)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background { if isChosen { RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(hex: 0xFFA36A, opacity: 0.22)) } }
            .overlay { if isChosen { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Theme.accent.opacity(0.7), lineWidth: 1.5) } }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
