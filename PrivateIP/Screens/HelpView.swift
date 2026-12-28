import PrivateIPCore
import SwiftUI

struct HelpView: View {
    @Environment(AppModel.self) private var model
    @State private var hint: String?

    var body: some View {
        NavigationStack {
            Page(title: "What’s wrong?", subtitle: "Tap one. AI does the rest.") {
                Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                    GridRow {
                        tile("nosign", "Site blocked", "Won’t open") { hint = "Paste the site’s link below, like example.com." }
                        tile("gauge.with.needle", "Slow", "Pages load slowly") { model.startFix(.slow) }
                    }
                    GridRow {
                        tile("waveform.path.ecg", "Drops", "Keeps disconnecting") { model.startFix(.drops) }
                        tile("wifi", "Hotel Wi-Fi", "Won’t connect") { model.startFix(.hotelWiFi) }
                    }
                }
                if let hint { Text(hint).font(.app(15, .medium)).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
                AIBar(placeholder: "Type or paste a link") { hint = model.ask($0) }.padding(.vertical, 12)
                NavigationLink { SupportView() } label: {
                    InfoRow(icon: "person", title: "Talk to a human", detail: "Reply within 12 hours") { Chevron() }
                        .padding(.horizontal, 16).padding(.vertical, 10).glass(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tile(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Card {
                VStack(alignment: .leading, spacing: 3) {
                    IconCircle(systemName: icon, filled: true, size: 46).padding(.bottom, 12)
                    Text(title).font(.app(17, .semibold)).foregroundStyle(.white)
                    Text(detail).font(.app(14)).foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

struct SupportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Page(title: "A real person", subtitle: "Replies within 12 hours.") {
            if model.isDemo {
                Text("Demo. Messages stay on this iPhone and nobody gets them yet.")
                    .font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            }
            ForEach(model.messages) { message in
                Text(message.text).font(.app(17)).foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Theme.accentFill, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 22))
                    .padding(.leading, 60).frame(maxWidth: .infinity, alignment: .trailing)
            }
            Text("Please don’t share your password or card number here.")
                .font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.top, 8)
        }
        .defaultScrollAnchor(model.messages.isEmpty ? .top : .bottom)
        .safeAreaInset(edge: .bottom) {
            AIBar(placeholder: "Write a message", showsSparkle: false) { model.send($0) }.padding(.horizontal, 16).padding(.bottom, 12)
        }
        .navigationTitle("Support").navigationBarTitleDisplayMode(.inline)
    }
}
