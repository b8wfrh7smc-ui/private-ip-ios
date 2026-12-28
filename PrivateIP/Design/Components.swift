import PrivateIPCore
import SwiftUI

/// Where the rendered globe sits once the image fills the screen.
struct GlobeLayout {
    let size: CGSize
    private var scale: CGFloat { max(size.width / GlobeProjection.imageWidth, size.height / GlobeProjection.imageHeight) }
    var imageSize: CGSize { CGSize(width: GlobeProjection.imageWidth * scale, height: GlobeProjection.imageHeight * scale) }
    /// Top edge of the globe on the Home backgrounds.
    var homeHorizon: CGFloat { 1040 * scale }

    func screenPoint(_ p: (x: Double, y: Double)) -> CGPoint {
        CGPoint(x: p.x * scale + (size.width - imageSize.width) / 2, y: p.y * scale)
    }
}

struct GlobeBackground: View {
    let image: String

    var body: some View {
        GeometryReader { geo in
            let layout = GlobeLayout(size: geo.size)
            Image(image).resizable()
                .frame(width: layout.imageSize.width, height: layout.imageSize.height)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
        }
        .background(Theme.background)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct Heading: View {
    let title: String
    let subtitle: String
    var alignment: TextAlignment = .center

    var body: some View {
        VStack(alignment: alignment == .leading ? .leading : .center, spacing: 6) {
            Text(title).font(.app(40, .medium, relativeTo: .largeTitle)).tracking(-1.6)
                .foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.app(17)).foregroundStyle(Theme.secondary)
        }
        .multilineTextAlignment(alignment)
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        .shadow(color: .black.opacity(0.4), radius: 8)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading).glass(RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

extension View {
    func glass(_ shape: some InsettableShape) -> some View {
        background { shape.fill(Theme.card) }
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(Theme.edge, lineWidth: 1) }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.app(18, .semibold)).foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(Theme.accentFill, in: Capsule())
            .shadow(color: Color(hex: 0xFF9A5C, opacity: isEnabled ? 0.45 : 0), radius: 18)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(Capsule())
    }
}

struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.app(17, .semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58)
            .glass(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

struct LinkButtonStyle: ButtonStyle {
    var color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.app(16, .medium)).foregroundStyle(color)
            .frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct IconCircle: View {
    let systemName: String
    var filled = false
    var size: CGFloat = 42

    var body: some View {
        Image(systemName: systemName).font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(filled ? Theme.orbIcon : .white)
            .frame(width: size, height: size)
            .background { if filled { Circle().fill(Theme.accentFill) } else { Circle().fill(.white.opacity(0.12)) } }
            .accessibilityHidden(true)
    }
}

/// Icon, two lines of text and something on the right.
struct InfoRow<Trailing: View>: View {
    let icon: String
    let title: String
    let detail: String
    var filled = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            IconCircle(systemName: icon, filled: filled)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.app(17, .semibold)).foregroundStyle(.white)
                Text(detail).font(.app(14)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

extension InfoRow where Trailing == EmptyView {
    init(icon: String, title: String, detail: String, filled: Bool = false) {
        self.init(icon: icon, title: title, detail: detail, filled: filled) { EmptyView() }
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).accessibilityHidden(true)
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.vertical, 6) }
}

/// The big round button and its ring.
struct Orb: View {
    let systemName: String
    var lit = true
    var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(lit ? 0.35 : 0.22), lineWidth: spinning ? 4 : 1.5).frame(width: 170, height: 170)
            if spinning {
                Circle().trim(from: 0, to: 0.55).stroke(Theme.accentFill, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .frame(width: 170, height: 170).rotationEffect(.degrees(angle - 90))
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { angle = 360 }
                    }
            }
            Circle().fill(lit
                ? RadialGradient(colors: [.white, Color(hex: 0xFFE6D0), Color(hex: 0xFFB27F)], center: UnitPoint(x: 0.4, y: 0.25), startRadius: 4, endRadius: 125)
                : RadialGradient(colors: [Color(hex: 0x6C7290), Color(hex: 0x2A3150), Color(hex: 0x1A203A)], center: UnitPoint(x: 0.42, y: 0.2), startRadius: 4, endRadius: 125))
                .overlay { if !lit { Circle().strokeBorder(Theme.edge, lineWidth: 1) } }
                .frame(width: 145, height: 145)
                .shadow(color: Color(hex: 0xFFA868, opacity: lit ? 0.7 : 0), radius: 34)
            Image(systemName: systemName).font(.system(size: 52, weight: .semibold)).foregroundStyle(lit ? Theme.orbIcon : .white)
        }
        .contentShape(Circle())
    }
}

/// The glowing text bar with a microphone. Shows a send button once there is text.
struct AIBar: View {
    let placeholder: String
    var showsSparkle = true
    let onSubmit: (String) -> Void
    @State private var text = ""
    @State private var dictation = Dictation()
    @FocusState private var focused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                if showsSparkle { Image(systemName: "sparkles").font(.system(size: 20)).foregroundStyle(Theme.accent).accessibilityHidden(true) }
                TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(.white.opacity(0.92)))
                    .font(.app(17)).foregroundStyle(.white).focused($focused)
                    .textInputAutocapitalization(showsSparkle ? .never : .sentences).autocorrectionDisabled(showsSparkle)
                    .submitLabel(.send).onSubmit(submit).accessibilityLabel(placeholder)
                Button {
                    if !isEmpty && !dictation.isListening { submit() } else { Task { await dictation.toggle { text = $0 } } }
                } label: {
                    Image(systemName: dictation.isListening ? "stop.fill" : isEmpty ? "mic" : "arrow.up")
                        .font(.system(size: 18, weight: .semibold)).foregroundStyle(.black)
                        .frame(width: 46, height: 46).background(.white, in: Circle())
                }
                .accessibilityLabel(dictation.isListening ? "Stop listening" : isEmpty ? "Speak" : "Send")
            }
            .padding(.leading, 20).padding(.trailing, 9).frame(minHeight: 64)
            .background(Color(hex: 0x0A0F20), in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.aiEdge, lineWidth: 2) }
            .background { Capsule().fill(Theme.aiEdge).blur(radius: 14).opacity(0.55) }
            .onTapGesture { focused = true }
            if let error = dictation.error {
                Text(error).font(.app(14)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            }
        }
        .onDisappear { dictation.stop() }
    }

    private func submit() {
        guard !isEmpty else { return }
        dictation.stop()
        let sent = text
        text = ""
        focused = false
        onSubmit(sent)
    }
}

/// Shown wherever the app could otherwise look like it protects someone.
struct DemoBadge: View {
    var body: some View {
        Text("Demo. Your traffic is not protected yet.").font(.app(13, .semibold)).foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.accent, in: Capsule())
    }
}

/// A scrolling page: globe behind, heading on top, cards below.
struct Page<Content: View>: View {
    let title: String
    let subtitle: String
    var image = "earth_horizon"
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Heading(title: title, subtitle: subtitle).padding(.top, 20).padding(.bottom, 36)
                content
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background { GlobeBackground(image: image) }
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}
