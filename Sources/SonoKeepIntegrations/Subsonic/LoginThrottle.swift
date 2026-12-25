import Foundation
import Network

/// Slows down password guessing. After 20 wrong passwords in a row a client has to wait, twice as long each time.
struct LoginThrottle {
    static let freeAttempts = 20
    private static let maxClients = 1_000

    private var clients: [String: (failures: Int, lockedUntil: Date)] = [:]

    func isLocked(_ client: String, now: Date = Date()) -> Bool {
        clients[client].map { $0.lockedUntil > now } ?? false
    }

    func retryAfterSeconds(_ client: String, now: Date = Date()) -> Int? {
        guard let until = clients[client]?.lockedUntil else { return nil }
        let remaining = until.timeIntervalSince(now)
        guard remaining > 0, remaining.isFinite else { return nil }
        return max(1, Int(ceil(min(remaining, 300))))
    }

    mutating func recordFailure(_ client: String, now: Date = Date()) {
        if clients.count >= Self.maxClients, clients[client] == nil { clients = clients.filter { $0.value.lockedUntil > now } }
        let failures = (clients[client]?.failures ?? 0) + 1
        let steps = failures - Self.freeAttempts
        let wait = steps < 0 ? 0 : min(300, 15 * pow(2, Double(min(steps, 10))))
        clients[client] = (failures, now.addingTimeInterval(wait))
    }

    mutating func recordSuccess(_ client: String) {
        clients[client] = nil
    }

    /// One device can use any number of addresses in its IPv6 network, so that network counts as one client.
    static func client(for endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "unknown" }
        if case .ipv6(let address) = host, address.asIPv4 == nil {
            return address.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        return "\(host)"
    }
}
