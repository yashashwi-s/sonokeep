import CryptoKit
import Foundation
import Security

// MARK: - Pairing Models & Errors

public enum SyncPairingError: Error, LocalizedError, Sendable, Equatable {
    case noActiveSession
    case expired
    case lockedOut
    case alreadyConsumed
    case invalidCode(remainingAttempts: Int)
    case invalidKeyMaterial(String)
    case invalidServerProof

    public var errorDescription: String? {
        switch self {
        case .noActiveSession:
            return String(localized: "No active pairing session on Mac.")
        case .expired:
            return String(localized: "Pairing code expired. Generate a new 6-digit code on your Mac.")
        case .lockedOut:
            return String(localized: "Too many incorrect pairing attempts. Generate a new 6-digit code on your Mac.")
        case .alreadyConsumed:
            return String(localized: "This 6-digit pairing code has already been used.")
        case .invalidCode(let remaining):
            return String(localized: "Incorrect pairing code (\(remaining) attempts remaining).")
        case .invalidKeyMaterial(let msg):
            return String(localized: "Invalid pairing key material: \(msg)")
        case .invalidServerProof:
            return String(localized: "Server pairing confirmation failed. Verify the 6-digit code and try again.")
        }
    }
}

public struct SyncPairingSessionSnapshot: Sendable, Hashable {
    public let sessionID: UUID
    public let code: String
    public let createdAt: Date
    public let expiresAt: Date
    public let failedAttempts: Int
    public let remainingAttempts: Int
    public let isConsumed: Bool
    public let isLockedOut: Bool

    public func isExpired(at now: Date = Date()) -> Bool {
        now > expiresAt
    }
}

public struct SyncPairingResult: Sendable, Hashable {
    public let peerID: String
    public let displayName: String
    public let deviceModel: String
    public let persistentPSK: Data
    public let pairedAt: Date
    public let syncPort: UInt16

    public init(
        peerID: String,
        displayName: String,
        deviceModel: String,
        persistentPSK: Data,
        pairedAt: Date = Date(),
        syncPort: UInt16 = 0
    ) {
        self.peerID = peerID
        self.displayName = displayName
        self.deviceModel = deviceModel
        self.persistentPSK = persistentPSK
        self.pairedAt = pairedAt
        self.syncPort = syncPort
    }
}

// MARK: - Pairing Manager (Single-Use 6-Digit Code + HKDF + X25519 -> Persistent 256-Bit PSK)

/// Manages single-use 6-digit pairing sessions on Mac and ephemeral-to-persistent key agreement
/// on both Mac and iPhone/iPad.
public final class SyncPairingManager: @unchecked Sendable {
    public static let codeLength = 6
    public static let defaultTTLSeconds: TimeInterval = 180
    public static let maxAttempts = 5

    public static let ephemeralPSKSalt = "sonokeep-pair-v2-salt"
    public static let ephemeralPSKInfo = "sonokeep-pair-v2"
    public static let ephemeralPSKIdentity = "sonokeep-pair-v2"
    public static let persistentPSKInfoPrefix = "sonokeep-peer-psk-v2"

    private struct ActiveSession {
        let sessionID: UUID
        let code: String
        let ephemeralPSK: Data
        let createdAt: Date
        let expiresAt: Date
        var failedAttempts: Int = 0
        var isConsumed: Bool = false
    }

    private let lock = NSLock()
    private let pskStore: any SyncPSKStore
    private var session: ActiveSession?

    public init(pskStore: any SyncPSKStore = SyncKeychainStore()) {
        self.pskStore = pskStore
    }

    // MARK: - Cryptographic Helpers (Pure & Shared by Mac and iOS)

    /// Generates a cryptographically random 6-digit numeric pairing code (`000000`...`999999`).
    public static func generateSixDigitCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let value: UInt32
        if status == errSecSuccess {
            value = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
        } else {
            var rng = SystemRandomNumberGenerator()
            value = UInt32.random(in: 0..<1_000_000, using: &rng)
        }
        return String(format: "%06u", value % 1_000_000)
    }

    /// Generates `count` cryptographically secure random bytes.
    public static func generateRandomBytes(count: Int = 32) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(1, count))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<bytes.count {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return Data(bytes)
    }

    /// Derives the ephemeral 256-bit TLS-PSK from the 6-digit pairing code via HKDF-SHA256 (`"sonokeep-pair-v2"`).
    public static func deriveEphemeralPairingPSK(fromSixDigitCode code: String) -> Data {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let ikm = SymmetricKey(data: Data(normalized.utf8))
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: Data(ephemeralPSKSalt.utf8),
            info: Data(ephemeralPSKInfo.utf8),
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Computes client HMAC-SHA256 proof binding `clientPeerID`, X25519 public key, and nonce to the ephemeral pairing PSK.
    public static func computeClientCodeProof(
        ephemeralPSK: Data,
        clientPeerID: String,
        clientPublicKey: Data,
        clientNonce: Data
    ) -> Data {
        let key = SymmetricKey(data: ephemeralPSK)
        var msg = Data(clientPeerID.utf8)
        msg.append(0x7C)
        msg.append(clientPublicKey)
        msg.append(clientNonce)
        return Data(HMAC<SHA256>.authenticationCode(for: msg, using: key))
    }

    /// Derives the fresh random 256-bit persistent per-peer PSK combining X25519 shared secret and both peers' 256-bit nonces.
    public static func derivePersistentPeerPSK(
        sharedSecret: SharedSecret,
        clientNonce: Data,
        serverNonce: Data,
        serverPeerID: String,
        clientPeerID: String
    ) -> Data {
        var noncePair = Data(capacity: clientNonce.count + serverNonce.count)
        noncePair.append(clientNonce)
        noncePair.append(serverNonce)
        let salt = Data(SHA256.hash(data: noncePair))
        let info = Data("\(persistentPSKInfoPrefix)|\(serverPeerID)|\(clientPeerID)".utf8)
        let derived = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Computes server confirmation HMAC proving Mac holds the identical persistent 256-bit PSK.
    public static func computeServerConfirmationProof(
        peerPSK: Data,
        serverPeerID: String,
        clientPeerID: String,
        clientNonce: Data,
        serverNonce: Data
    ) -> Data {
        let key = SymmetricKey(data: peerPSK)
        var msg = Data("confirm|\(serverPeerID)|\(clientPeerID)|".utf8)
        msg.append(clientNonce)
        msg.append(serverNonce)
        return Data(HMAC<SHA256>.authenticationCode(for: msg, using: key))
    }

    /// Constant-time byte comparison.
    public static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    // MARK: - Mac Server Pairing Lifecycle

    /// Opens a fresh single-use 6-digit pairing window (180s expiry, max 5 failed attempts).
    @discardableResult
    public func beginPairingSession(
        code: String? = nil,
        now: Date = Date(),
        ttlSeconds: TimeInterval = defaultTTLSeconds
    ) -> SyncPairingSessionSnapshot {
        let resolvedCode: String
        if let code, code.count == Self.codeLength, code.allSatisfy(\.isNumber) {
            resolvedCode = code
        } else {
            resolvedCode = Self.generateSixDigitCode()
        }
        let ephemeral = Self.deriveEphemeralPairingPSK(fromSixDigitCode: resolvedCode)
        let newSession = ActiveSession(
            sessionID: UUID(),
            code: resolvedCode,
            ephemeralPSK: ephemeral,
            createdAt: now,
            expiresAt: now.addingTimeInterval(max(1, ttlSeconds))
        )
        lock.lock()
        self.session = newSession
        lock.unlock()
        return snapshot(from: newSession)
    }

    public func activeSessionSnapshot(now: Date = Date()) -> SyncPairingSessionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { return nil }
        if session.isConsumed || now > session.expiresAt || session.failedAttempts >= Self.maxAttempts {
            return nil
        }
        return snapshot(from: session)
    }

    public func currentEphemeralPairingPSK(now: Date = Date()) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let session,
              !session.isConsumed,
              now <= session.expiresAt,
              session.failedAttempts < Self.maxAttempts else {
            return nil
        }
        return session.ephemeralPSK
    }

    /// Counts a pairing connection that failed its TLS handshake (a wrong code) as a failed attempt.
    /// Returns `true` when that used up the last attempt.
    public func recordFailedHandshake(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var current = session, current.sessionID == sessionID, !current.isConsumed else { return false }
        current.failedAttempts += 1
        session = current
        return current.failedAttempts >= Self.maxAttempts
    }

    public func cancelActiveSession() {
        lock.lock()
        session = nil
        lock.unlock()
    }

    /// Validates `pairInit`, performs X25519 key agreement, stores the fresh 256-bit persistent PSK
    /// in Keychain keyed by `clientPeerID`, and immediately invalidates the single-use 6-digit code.
    public func handlePairInit(
        _ initMsg: SyncPairInitMessage,
        serverPeerID: String,
        serverDisplayName: String,
        serverDeviceModel: String,
        syncPort: UInt16,
        now: Date = Date()
    ) throws -> (response: SyncPairCompleteMessage, result: SyncPairingResult) {
        guard initMsg.clientNonce.count == 32 else {
            throw SyncPairingError.invalidKeyMaterial("Client nonce must be 32 bytes")
        }
        let clientPubKey: Curve25519.KeyAgreement.PublicKey
        do {
            clientPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: initMsg.clientEphemeralPublicKey)
        } catch {
            throw SyncPairingError.invalidKeyMaterial("Invalid X25519 client public key")
        }

        // Validate session state + verify proof atomically under lock
        let validatedEphemeral: Data = try lock.withLock {
            guard var current = session else {
                throw SyncPairingError.noActiveSession
            }
            if current.isConsumed {
                throw SyncPairingError.alreadyConsumed
            }
            if now > current.expiresAt {
                session = nil
                throw SyncPairingError.expired
            }
            if current.failedAttempts >= Self.maxAttempts {
                throw SyncPairingError.lockedOut
            }

            let expectedProof = Self.computeClientCodeProof(
                ephemeralPSK: current.ephemeralPSK,
                clientPeerID: initMsg.clientPeerID,
                clientPublicKey: initMsg.clientEphemeralPublicKey,
                clientNonce: initMsg.clientNonce
            )

            guard Self.constantTimeEquals(expectedProof, initMsg.codeProof) else {
                current.failedAttempts += 1
                session = current
                if current.failedAttempts >= Self.maxAttempts {
                    throw SyncPairingError.lockedOut
                }
                throw SyncPairingError.invalidCode(remainingAttempts: Self.maxAttempts - current.failedAttempts)
            }

            // Immediately invalidate single-use 6-digit code so no second device can ever reuse it
            current.isConsumed = true
            session = current
            return current.ephemeralPSK
        }
        _ = validatedEphemeral

        // Generate fresh X25519 ephemeral keypair + fresh 256-bit server nonce -> persistent 256-bit peerPSK
        let serverPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let serverPublicKeyBytes = serverPrivateKey.publicKey.rawRepresentation
        let serverNonce = Self.generateRandomBytes(count: 32)
        let sharedSecret = try serverPrivateKey.sharedSecretFromKeyAgreement(with: clientPubKey)

        let peerPSK = Self.derivePersistentPeerPSK(
            sharedSecret: sharedSecret,
            clientNonce: initMsg.clientNonce,
            serverNonce: serverNonce,
            serverPeerID: serverPeerID,
            clientPeerID: initMsg.clientPeerID
        )

        try pskStore.savePSK(peerPSK, forPeerID: initMsg.clientPeerID)

        let serverProof = Self.computeServerConfirmationProof(
            peerPSK: peerPSK,
            serverPeerID: serverPeerID,
            clientPeerID: initMsg.clientPeerID,
            clientNonce: initMsg.clientNonce,
            serverNonce: serverNonce
        )

        let response = SyncPairCompleteMessage(
            serverPeerID: serverPeerID,
            serverDisplayName: serverDisplayName,
            serverDeviceModel: serverDeviceModel,
            serverEphemeralPublicKey: serverPublicKeyBytes,
            serverNonce: serverNonce,
            serverProof: serverProof,
            syncPort: syncPort
        )

        let result = SyncPairingResult(
            peerID: initMsg.clientPeerID,
            displayName: initMsg.clientDisplayName,
            deviceModel: initMsg.clientDeviceModel,
            persistentPSK: peerPSK,
            pairedAt: now,
            syncPort: syncPort
        )
        return (response, result)
    }

    private func snapshot(from s: ActiveSession) -> SyncPairingSessionSnapshot {
        SyncPairingSessionSnapshot(
            sessionID: s.sessionID,
            code: s.code,
            createdAt: s.createdAt,
            expiresAt: s.expiresAt,
            failedAttempts: s.failedAttempts,
            remainingAttempts: max(0, Self.maxAttempts - s.failedAttempts),
            isConsumed: s.isConsumed,
            isLockedOut: s.failedAttempts >= Self.maxAttempts
        )
    }

    // MARK: - iOS Client Pairing Handshake

    /// Client-side ephemeral X25519 handshake state used by iPhone/iPad during 6-digit code pairing.
    public struct ClientHandshake: Sendable {
        public let clientPeerID: String
        public let clientDisplayName: String
        public let clientDeviceModel: String
        public let ephemeralPSK: Data
        public let clientNonce: Data
        private let privateKey: Curve25519.KeyAgreement.PrivateKey

        public init(
            sixDigitCode: String,
            clientPeerID: String,
            clientDisplayName: String,
            clientDeviceModel: String
        ) {
            self.clientPeerID = clientPeerID
            self.clientDisplayName = clientDisplayName
            self.clientDeviceModel = clientDeviceModel
            self.ephemeralPSK = SyncPairingManager.deriveEphemeralPairingPSK(fromSixDigitCode: sixDigitCode)
            self.clientNonce = SyncPairingManager.generateRandomBytes(count: 32)
            self.privateKey = Curve25519.KeyAgreement.PrivateKey()
        }

        public func makePairInitMessage() -> SyncPairInitMessage {
            let pubBytes = privateKey.publicKey.rawRepresentation
            let proof = SyncPairingManager.computeClientCodeProof(
                ephemeralPSK: ephemeralPSK,
                clientPeerID: clientPeerID,
                clientPublicKey: pubBytes,
                clientNonce: clientNonce
            )
            return SyncPairInitMessage(
                clientPeerID: clientPeerID,
                clientDisplayName: clientDisplayName,
                clientDeviceModel: clientDeviceModel,
                clientEphemeralPublicKey: pubBytes,
                clientNonce: clientNonce,
                codeProof: proof
            )
        }

        /// Completes the X25519 agreement, verifies Mac's confirmation proof, and saves the persistent 256-bit PSK.
        public func complete(
            with response: SyncPairCompleteMessage,
            pskStore: any SyncPSKStore
        ) throws -> SyncPairingResult {
            guard response.serverNonce.count == 32 else {
                throw SyncPairingError.invalidKeyMaterial("Server nonce must be 32 bytes")
            }
            let serverPubKey: Curve25519.KeyAgreement.PublicKey
            do {
                serverPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: response.serverEphemeralPublicKey)
            } catch {
                throw SyncPairingError.invalidKeyMaterial("Invalid X25519 server public key")
            }

            let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: serverPubKey)
            let peerPSK = SyncPairingManager.derivePersistentPeerPSK(
                sharedSecret: sharedSecret,
                clientNonce: clientNonce,
                serverNonce: response.serverNonce,
                serverPeerID: response.serverPeerID,
                clientPeerID: clientPeerID
            )

            let expectedServerProof = SyncPairingManager.computeServerConfirmationProof(
                peerPSK: peerPSK,
                serverPeerID: response.serverPeerID,
                clientPeerID: clientPeerID,
                clientNonce: clientNonce,
                serverNonce: response.serverNonce
            )

            guard SyncPairingManager.constantTimeEquals(expectedServerProof, response.serverProof) else {
                throw SyncPairingError.invalidServerProof
            }

            try pskStore.savePSK(peerPSK, forPeerID: response.serverPeerID)

            return SyncPairingResult(
                peerID: response.serverPeerID,
                displayName: response.serverDisplayName,
                deviceModel: response.serverDeviceModel,
                persistentPSK: peerPSK,
                pairedAt: Date(),
                syncPort: response.syncPort
            )
        }
    }
}
