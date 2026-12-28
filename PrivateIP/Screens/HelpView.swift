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
    /// Not sent, so the user does not have to type it again.
    @State private var unsent: String?

    var body: some View {
        Page(title: "A real person", subtitle: "Replies within 12 hours.") {
            if model.isDemo {
                note("Demo. Messages stay on this iPhone and nobody gets them yet.")
            } else if model.hubFailed {
                note("Couldn’t load your messages. Check your internet.")
            }
            ForEach(model.messages) { bubble($0) }
            if let unsent {
                Text(unsent).font(.app(17)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 60)
                Button("Not sent. Try again") { send(unsent) }.buttonStyle(LinkButtonStyle(color: Theme.bad))
            }
            note(model.messages.isEmpty ? "Please don’t share your password or card number here." : "Our answer shows up here. We delete messages after 90 days.").padding(.top, 8)
        }
        .defaultScrollAnchor(model.messages.isEmpty ? .top : .bottom)
        .safeAreaInset(edge: .bottom) {
            AIBar(placeholder: "Write a message", showsSparkle: false) { send($0) }.padding(.horizontal, 16).padding(.bottom, 12)
        }
        .navigationTitle("Support").navigationBarTitleDisplayMode(.inline)
        .task {
            repeat { await model.loadMessages() } while !model.isDemo && (try? await Task.sleep(for: .seconds(20))) != nil
        }
    }

    private func send(_ text: String) {
        Task { unsent = await model.send(text) ? nil : text }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
    }

    private func bubble(_ message: SupportMessage) -> some View {
        let isTheirs = message.fromSupport
        let shape = UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: isTheirs ? 6 : 22, bottomTrailingRadius: isTheirs ? 22 : 6, topTrailingRadius: 22)
        return Text(message.text).font(.app(17)).foregroundStyle(isTheirs ? .white : Theme.onAccent)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(isTheirs ? AnyShapeStyle(Color(hex: 0x2A3350)) : AnyShapeStyle(Theme.accentFill), in: shape)
            .padding(isTheirs ? .trailing : .leading, 60).frame(maxWidth: .infinity, alignment: isTheirs ? .leading : .trailing)
            .accessibilityLabel((isTheirs ? "Support: " : "You: ") + message.text)
    }
}
