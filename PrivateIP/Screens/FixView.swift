import PrivateIPCore
import SwiftUI

struct FixView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var hint: String?

    var body: some View {
        NavigationStack {
            Group {
                switch model.fix {
                case .running(_, let steps): running(steps)
                case .finished(_, .fixed(let title, let server, let from, let tests, let seconds)):
                    fixed(title, server, from, tests, seconds)
                case .finished(let problem, .notFixed(let title, let reason, let tests)): notFixed(problem, title, reason, tests)
                case .finished(let problem, .needsWiFiLogin): wifiLogin(problem)
                case nil: Color.clear.background { GlobeBackground(image: "earth_on") }
                }
            }
            .navigationTitle("AI Help").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.closeFix() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Back")
                }
                if case .finished = model.fix {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { SupportView() } label: { Image(systemName: "headphones") }.accessibilityLabel("Talk to a human")
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    // MARK: Fixing

    private func running(_ steps: [FixStep]) -> some View {
        VStack(spacing: 24) {
            Heading(title: "Fixing it", subtitle: "Stay here, it’s quick").padding(.top, 12)
            Spacer()
            Card {
                VStack(spacing: 0) {
                    ForEach(steps) { step in
                        if step.id > 0 { RowDivider() }
                        HStack(spacing: 14) {
                            stepIcon(step.state)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title).font(.app(17, .semibold)).foregroundStyle(.white)
                                Text(step.detail).font(.app(14)).foregroundStyle(Theme.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 50).opacity(step.state == .waiting ? 0.55 : 1)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Button("Cancel") { model.closeFix() }.buttonStyle(GlassButtonStyle())
        }
        .padding(.horizontal, 16).padding(.bottom, 32)
        .background { OrbOnHorizon { Orb(systemName: "sparkles", spinning: true).accessibilityHidden(true) } }
        .background { GlobeBackground(image: "earth_on") }
    }

    @ViewBuilder private func stepIcon(_ state: FixStep.State) -> some View {
        switch state {
        case .done: IconCircle(systemName: "checkmark", filled: true)
        case .failed: IconCircle(systemName: "xmark")
        case .waiting: IconCircle(systemName: "arrow.clockwise")
        case .running: ProgressView().tint(Theme.accent).frame(width: 42, height: 42).background(.white.opacity(0.12), in: Circle())
        }
    }

    // MARK: Fixed

    private func fixed(_ title: String, _ server: Location, _ from: Location?, _ tests: [ServerTest], _ seconds: Int) -> some View {
        VStack(spacing: 16) {
            Heading(title: title, subtitle: "Fixed in \(seconds) second\(seconds == 1 ? "" : "s")", alignment: .leading).padding(.top, 12)
            if model.isDemo { DemoBadge().frame(maxWidth: .infinity, alignment: .leading) }
            Spacer()
            if tests.count > 1 { chart(server, tests) } else {
                Card { InfoRow(icon: "checkmark", title: "You’re on \(server.city)", detail: "Checked and working", filled: true) }
            }
            HStack(spacing: 10) {
                Button("Site blocked") { hint = "Paste the site’s link below, like example.com." }.buttonStyle(GlassButtonStyle())
                Button("Slow") { model.startFix(.slow) }.buttonStyle(GlassButtonStyle())
                Button("Drops") { model.startFix(.drops) }.buttonStyle(GlassButtonStyle())
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            if let hint { Text(hint).font(.app(14)).foregroundStyle(Theme.accent) }
            AIBar(placeholder: "Type or paste a link") { hint = model.ask($0) }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .background { RouteMap(server: server, from: from, fromIsBlocked: tests.contains { $0.location == from && !$0.works }) }
    }

    private func chart(_ server: Location, _ tests: [ServerTest]) -> some View {
        let best = tests.filter(\.works).compactMap(\.latencyMs).min() ?? 1
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("AI tested \(tests.count) servers and chose \(server.shortName)").font(.app(17, .semibold)).foregroundStyle(.white)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(shown(tests, server)) { test in
                        let isChosen = test.location == server
                        VStack(spacing: 7) {
                            Text(test.works ? test.latencyMs.map { "\($0) ms" } ?? "Works" : "Blocked")
                                .font(.app(13, .semibold)).foregroundStyle(test.works ? (isChosen ? Theme.accent : Theme.secondary) : Theme.bad)
                            RoundedRectangle(cornerRadius: test.works ? 11 : 5, style: .continuous)
                                .fill(test.works ? (isChosen ? AnyShapeStyle(Theme.accentFill) : AnyShapeStyle(Color(hex: 0x5D6A92))) : AnyShapeStyle(Theme.bad))
                                .frame(width: 34, height: test.works ? 26 + 52 * CGFloat(best) / CGFloat(max(test.latencyMs ?? best, 1)) : 10)
                            Text(test.location.shortName).font(.app(13, isChosen ? .semibold : .regular)).foregroundStyle(isChosen ? .white : Theme.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    /// Five fit on the screen: the chosen one, then the ones that were blocked, then the fastest.
    private func shown(_ tests: [ServerTest], _ server: Location) -> [ServerTest] {
        guard tests.count > 5 else { return tests }
        let rank = { (t: ServerTest) in t.location == server ? -2 : t.works ? t.latencyMs ?? Int.max : -1 }
        let keep = Set(tests.sorted { rank($0) < rank($1) }.prefix(5).map(\.id))
        return tests.filter { keep.contains($0.id) }
    }

    // MARK: Not fixed

    private func notFixed(_ problem: Problem, _ title: String, _ reason: String, _ tests: [ServerTest]) -> some View {
        VStack(spacing: 16) {
            Heading(title: title, subtitle: reason).padding(.top, 12)
            Spacer()
            if !tests.isEmpty {
                Card {
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(tests.prefix(5)) { test in
                            VStack(spacing: 8) {
                                Image(systemName: "xmark").foregroundStyle(Theme.bad).frame(width: 44, height: 44).background(Theme.bad.opacity(0.28), in: Circle())
                                Text(test.location.shortName).font(.app(13)).foregroundStyle(Theme.secondary).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Blocked on " + tests.map(\.location.city).joined(separator: ", "))
                .padding(.bottom, 20)
            }
            NavigationLink("Talk to a human") { SupportView() }.buttonStyle(PrimaryButtonStyle())
            if case .siteBlocked = problem {
                Button { model.pause(); model.closeFix() } label: {
                    VStack(spacing: 3) {
                        Text("Pause VPN for 5 minutes")
                        Text("The site will see your real IP").font(.app(14)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.vertical, 12)
                }
                .buttonStyle(GlassButtonStyle())
            }
            Button("Try again") { model.startFix(problem) }.buttonStyle(LinkButtonStyle())
        }
        .padding(.horizontal, 16).padding(.bottom, 40)
        .background { GlobeBackground(image: "earth_off") }
    }

    private func wifiLogin(_ problem: Problem) -> some View {
        VStack(spacing: 16) {
            Heading(title: "Log in to the Wi-Fi", subtitle: "The VPN is off so the login page can open.\nWe turn it back on after.").padding(.top, 12)
            Spacer()
            Button("Open login page") { openURL(URL(string: "http://captive.apple.com")!) }.buttonStyle(PrimaryButtonStyle())
            Button("I’ve logged in") { model.startFix(problem) }.buttonStyle(GlassButtonStyle())
        }
        .padding(.horizontal, 16).padding(.bottom, 40)
        .background { OrbOnHorizon { Orb(systemName: "wifi").accessibilityHidden(true) } }
        .background { GlobeBackground(image: "earth_on") }
    }
}

/// The globe with the old server crossed out and the new one lit.
private struct RouteMap: View {
    let server: Location
    let from: Location?
    let fromIsBlocked: Bool

    private var inUS: Bool { server.region == .unitedStates }
    private var globe: GlobeProjection { inUS ? .routeUS : .routeEurope }

    var body: some View {
        ZStack {
            GlobeBackground(image: inUS ? "earth_route_us" : "earth_route_eu")
            GeometryReader { geo in
                let layout = GlobeLayout(size: geo.size)
                let new = globe.point(server).map(layout.screenPoint)
                let old = from.flatMap { globe.point($0) }.map(layout.screenPoint)
                if let new, let old {
                    Path { p in
                        p.move(to: old)
                        p.addQuadCurve(to: new, control: CGPoint(x: (old.x + new.x) / 2, y: min(old.y, new.y) - 40))
                    }
                    .stroke(Theme.bad, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 6]))
                }
                if let old, let from {
                    Image(systemName: fromIsBlocked ? "xmark" : "circle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(fromIsBlocked ? Color(hex: 0xF0453A) : Color(hex: 0x5D6A92), in: Circle()).position(old)
                    label(fromIsBlocked ? "Blocked" : from.shortName, Theme.bad, near: old, in: geo.size)
                }
                if let new {
                    Circle().fill(.white).frame(width: 12, height: 12).padding(9).background(Color(hex: 0x6FC9FF, opacity: 0.4), in: Circle())
                        .shadow(color: Color(hex: 0x6FC9FF), radius: 10).position(new)
                    label(server.city, .white, near: new, in: geo.size)
                }
            }
            .ignoresSafeArea()
        }
        .accessibilityHidden(true)
    }

    private func label(_ text: String, _ color: Color, near point: CGPoint, in size: CGSize) -> some View {
        Text(text).font(.app(14, .semibold)).foregroundStyle(color).padding(.horizontal, 12).padding(.vertical, 7).glass(Capsule())
            .fixedSize().position(x: min(max(point.x, 64), size.width - 64), y: point.y + 36)
    }
}
