#if canImport(Network)
import Foundation
import Network

/// Real measurements over the network.
public enum Probe {
    /// Best of two tries for each server, at the same time.
    /// - Parameter outsideVPN: skips the tunnel, so the number is for this iPhone and not for the current server.
    public static func delays(_ hosts: [String: String], outsideVPN: Bool) async -> [String: Int] {
        await withTaskGroup(of: (String, Int?).self) { group in
            for (id, host) in hosts {
                group.addTask {
                    var best: Int?
                    for _ in 0..<2 {
                        if let ms = await delay(host, TunnelConfig.delayPort, outsideVPN: outsideVPN) { best = min(best ?? ms, ms) }
                    }
                    return (id, best)
                }
            }
            var result: [String: Int] = [:]
            for await (id, ms) in group { result[id] = ms }
            return result
        }
    }

    /// Time to open a connection, in milliseconds. Nil if there was no answer in 3 seconds.
    public static func delay(_ host: String, _ port: Int, outsideVPN: Bool = false) async -> Int? {
        let parameters = NWParameters.tcp
        if outsideVPN { parameters.prohibitedInterfaceTypes = [.other] }
        let start = ContinuousClock.now
        let connection = NWConnection(host: .init(host), port: .init(rawValue: UInt16(port))!, using: parameters)
        defer { connection.cancel() }
        guard await ready(connection, timeout: 3) else { return nil }
        return max(1, Int((ContinuousClock.now - start) / .milliseconds(1)))
    }

    /// Downloads random data from the current server for up to 3 seconds or 12 MB.
    public static func speedMbps() async -> Double? {
        let connection = NWConnection(host: .init(TunnelConfig.dns), port: .init(rawValue: UInt16(TunnelConfig.speedPort))!, using: .tcp)
        defer { connection.cancel() }
        guard await ready(connection, timeout: 4) else { return nil }
        let start = ContinuousClock.now
        var bytes = 0, counted = 0, countFrom = start
        // The first 1 MB is left out: every connection starts slowly.
        while bytes < 12_000_000, ContinuousClock.now - start < .seconds(3) {
            let n = await receive(connection, timeout: 3)
            if n == 0 { break }
            bytes += n
            if counted == 0, bytes >= 1_000_000 { countFrom = .now; counted = bytes }
        }
        let measured = bytes - counted
        let seconds = (ContinuousClock.now - countFrom) / .seconds(1)
        guard measured > 50_000, seconds > 0.01 else { return nil }
        return Double(measured) * 8 / 1_000_000 / seconds
    }

    private static func ready(_ connection: NWConnection, timeout: Double) async -> Bool {
        await firstAnswer(timeout: timeout, fallback: false) { done in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: done(true)
                case .failed, .cancelled: done(false)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    private static func receive(_ connection: NWConnection, timeout: Double) async -> Int {
        await firstAnswer(timeout: timeout, fallback: 0) { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, _ in done(data?.count ?? 0) }
        }
    }
}
#endif
