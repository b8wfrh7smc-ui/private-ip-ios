import Foundation

/// What the user typed or said in the AI bar. Version 1 understands a link or one of the four problems.
public enum HelpInput: Equatable, Sendable {
    case problem(Problem)
    /// The user says a site is blocked but gave no link.
    case needsLink
    case human
    case unknown

    public static func parse(_ text: String) -> HelpInput {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return .unknown }
        if let url = firstLink(in: clean) { return .problem(.siteBlocked(url)) }

        let words = Set(clean.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func has(_ list: String...) -> Bool { !words.isDisjoint(with: list) }

        if has("human", "person", "agent", "refund") { return .human }
        if has("hotel", "airport", "captive", "login") { return .problem(.hotelWiFi) }
        if has("slow", "slowly", "speed", "buffering", "lag", "laggy") { return .problem(.slow) }
        if has("drop", "drops", "dropping", "disconnect", "disconnects", "disconnecting", "disconnected") { return .problem(.drops) }
        if has("blocked", "block", "blocks", "site", "website", "page", "unblock") { return .needsLink }
        return .unknown
    }

    /// Accepts "example.com", "https://example.com/page" and links inside a sentence. Keeps only the host.
    static func firstLink(in text: String) -> URL? {
        for raw in text.split(whereSeparator: \.isWhitespace) {
            var token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]<>\"'“”‘’"))
            if token.hasPrefix("https://") { token.removeFirst(8) } else if token.hasPrefix("http://") { token.removeFirst(7) }
            let host = token.prefix { !"/?#:".contains($0) }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count >= 2, let last = labels.last, last.count >= 2, last.allSatisfy(\.isLetter),
                  labels.allSatisfy({ l in !l.isEmpty && !l.hasPrefix("-") && !l.hasSuffix("-") && l.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
            else { continue }
            if let url = URL(string: "https://\(host)") { return url }
        }
        return nil
    }
}
