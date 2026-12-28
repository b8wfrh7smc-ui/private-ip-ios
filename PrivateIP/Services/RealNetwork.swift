import Foundation
import PrivateIPCore

/// Real checks for AI Help. Nothing is stored: every check uses its own session without cookies or cache.
struct RealNetwork: NetworkChecker {
    private static let browser = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let applePage = URL(string: "http://captive.apple.com/hotspot-detect.html")!

    private func load<T>(_ url: URL, timeout: TimeInterval, _ read: (URLSession, URLRequest) async throws -> T) async throws -> T {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = timeout
        settings.timeoutIntervalForResource = timeout * 2
        settings.waitsForConnectivity = false
        let session = URLSession(configuration: settings)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        // Some sites refuse anything that is not a browser.
        request.setValue(Self.browser, forHTTPHeaderField: "User-Agent")
        return try await read(session, request)
    }

    func check(site: URL) async -> SiteCheck {
        do {
            // Only the start of the answer. The page itself is not downloaded.
            let status = try await load(site, timeout: 10) { try await $0.bytes(for: $1).1 as? HTTPURLResponse }?.statusCode
            return .from(status: status)
        } catch let error as URLError where error.code == .cannotFindHost {
            // The name does not exist, or our own connection is broken. Only the first one is the site's fault.
            return .from(status: nil, nameNotFound: await applePageOpens() == true)
        } catch {
            return .from(status: nil)
        }
    }

    func needsWiFiLogin() async -> Bool { await applePageOpens() == false }

    /// Apple's test page says "Success". A Wi-Fi login page answers with something else. Nil means no answer at all.
    private func applePageOpens() async -> Bool? {
        guard let (data, _) = try? await load(Self.applePage, timeout: 6, { try await $0.data(for: $1) }) else { return nil }
        return String(decoding: data, as: UTF8.self).contains("Success")
    }

    /// Reaches the server through the tunnel five times in about 6 seconds.
    func isStable() async -> Bool {
        for i in 0..<5 {
            if i > 0 { try? await Task.sleep(for: .milliseconds(1500)) }
            if Task.isCancelled { return false }
            if await Probe.delay(TunnelConfig.dns, 53) == nil { return false }
        }
        return true
    }
}
