import Foundation
import Network

/// Slows down password guessing. After 20 wrong passwords in a row a client has to wait, twice as long each time.
struct LoginThrottle {
    static let freeAttempts = 20
    private static let maxClients = 1_000

    private struct CredentialDigest: Equatable {
        let low: UInt64
        let high: UInt64

        init(_ value: String) {
            var h1: UInt64 = 0xcbf29ce484222325
            var h2: UInt64 = 0x84222325cbf29ce4
            for byte in value.utf8 {
                h1 ^= UInt64(byte)
                h1 = h1 &* 0x100000001b3
                h2 = (h2 &* 0x00000100000001b3) ^ UInt64(byte) ^ (h1 >> 32)
            }
            self.low = h1
            self.high = h2
        }
    }

    private struct ClientState {
        var failures: Int
        var lockedUntil: Date
        var lastFailedDigest: CredentialDigest?
    }

    private var clients: [String: ClientState] = [:]

    func isLocked(_ client: String, now: Date = Date()) -> Bool {
        clients[client].map { $0.lockedUntil > now } ?? false
    }

    func retryAfterSeconds(_ client: String, now: Date = Date()) -> Int? {
        guard let until = clients[client]?.lockedUntil else { return nil }
        let remaining = until.timeIntervalSince(now)
        guard remaining > 0, remaining.isFinite else { return nil }
        return max(1, Int(ceil(min(remaining, 300))))
    }

    mutating func recordFailure(_ client: String, credential: String? = nil, now: Date = Date()) {
        if clients.count >= Self.maxClients, clients[client] == nil {
            clients = clients.filter { $0.value.lockedUntil > now }
        }
        let digest = credential.map(CredentialDigest.init)
        if let digest, let existing = clients[client], existing.lastFailedDigest == digest {
            // Repeating the exact same stale credential does not escalate lockout for other credentials.
            return
        }
        let failures = (clients[client]?.failures ?? 0) + 1
        let steps = failures - Self.freeAttempts
        let wait = steps < 0 ? 0 : min(300, 15 * pow(2, Double(min(steps, 10))))
        clients[client] = ClientState(
            failures: failures,
            lockedUntil: now.addingTimeInterval(wait),
            lastFailedDigest: digest
        )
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
