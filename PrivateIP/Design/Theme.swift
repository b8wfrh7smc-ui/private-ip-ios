import SwiftUI

enum Theme {
    static let background = Color(hex: 0x050810)
    static let accent = Color(hex: 0xFFC296)
    static let secondary = Color(hex: 0xC3C9DC)
    static let onAccent = Color(hex: 0x3A1505)
    static let orbIcon = Color(hex: 0xA63A0C)
    static let bad = Color(hex: 0xFF9A92)
    static let good = Color(hex: 0x7EE2A8)
    static let load = Color(hex: 0xA9BCFF)

    static let accentFill = LinearGradient(colors: [Color(hex: 0xFFE3C8), Color(hex: 0xFFA36A)], startPoint: .top, endPoint: .bottom)
    static let card = LinearGradient(colors: [Color(hex: 0x3A4055, opacity: 0.82), Color(hex: 0x12182F, opacity: 0.88)], startPoint: .topLeading, endPoint: .center)
    static let edge = LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.08), .white.opacity(0.28)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let aiEdge = LinearGradient(colors: [Color(hex: 0x6FC9FF), Color(hex: 0x6C7BFF), Color(hex: 0xFF8A5C), Color(hex: 0xFFB27A)], startPoint: .leading, endPoint: .trailing)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

extension Font {
    enum AppWeight: String { case regular = "Regular", medium = "Medium", semibold = "SemiBold" }

    /// Instrument Sans, scaled with the user's text size.
    static func app(_ size: CGFloat, _ weight: AppWeight = .regular, relativeTo style: TextStyle = .body) -> Font {
        .custom("InstrumentSans-\(weight.rawValue)", size: size, relativeTo: style)
    }
}
