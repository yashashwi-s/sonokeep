import CryptoKit
import Foundation
import Network
import Security

// MARK: - Persistent PSK Credential & Keychain Storage

public struct SyncPSKCredential: Sendable, Hashable {
    public let identity: String
    public let psk: Data

    public init(identity: String, psk: Data) {
        self.identity = identity
        self.psk = psk
    }
}

public enum SyncKeychainError: Error, LocalizedError, Sendable {
    case osStatus(OSStatus)
    case invalidPSKLength(Int)

    public var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            return "Keychain operation failed with OSStatus \(status)."
        case .invalidPSKLength(let count):
            return "Expected 32-byte (256-bit) PSK, received \(count) bytes."
        }
    }
}

/// Persistence abstraction for per-peer 256-bit persistent PSKs (`SyncKeychainStore` in production,
/// `InMemorySyncPSKStore` in automated unit tests).
public protocol SyncPSKStore: Sendable {
    func savePSK(_ psk: Data, forPeerID peerID: String) throws
    func loadPSK(forPeerID peerID: String) throws -> Data?
    func deletePSK(forPeerID peerID: String) throws
    func allCredentials() throws -> [SyncPSKCredential]
}

/// Keychain-backed persistent 256-bit PSK store scoped to `"audio.sonokeep.sync.psk"` (this-device-only).
public final class SyncKeychainStore: SyncPSKStore, @unchecked Sendable {
    public static let defaultService = "audio.sonokeep.sync.psk"

    public let service: String
    public let accessGroup: String?

    public init(service: String = defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func savePSK(_ psk: Data, forPeerID peerID: String) throws {
        guard psk.count == 32 else {
            throw SyncKeychainError.invalidPSKLength(psk.count)
        }
        try deletePSK(forPeerID: peerID)

        var query = baseQuery(forPeerID: peerID)
        query[kSecValueData as String] = psk
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SyncKeychainError.osStatus(status)
        }
    }

    public func loadPSK(forPeerID peerID: String) throws -> Data? {
        var query = baseQuery(forPeerID: peerID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SyncKeychainError.osStatus(status)
        }
        return item as? Data
    }

    public func deletePSK(forPeerID peerID: String) throws {
        let query = baseQuery(forPeerID: peerID)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SyncKeychainError.osStatus(status)
        }
    }

    public func allCredentials() throws -> [SyncPSKCredential] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw SyncKeychainError.osStatus(status)
        }
        guard let rows = result as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String,
                  let data = row[kSecValueData as String] as? Data else {
                return nil
            }
            return SyncPSKCredential(identity: account, psk: data)
        }
    }

    private func baseQuery(forPeerID peerID: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: peerID
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Deterministic in-memory `SyncPSKStore` for unit tests and ephemeral sessions.
public final class InMemorySyncPSKStore: SyncPSKStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init(initial: [String: Data] = [:]) {
        self.storage = initial
    }

    public func savePSK(_ psk: Data, forPeerID peerID: String) throws {
        guard psk.count == 32 else {
            throw SyncKeychainError.invalidPSKLength(psk.count)
        }
        lock.lock()
        storage[peerID] = psk
        lock.unlock()
    }

    public func loadPSK(forPeerID peerID: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[peerID]
    }

    public func deletePSK(forPeerID peerID: String) throws {
        lock.lock()
        storage.removeValue(forKey: peerID)
        lock.unlock()
    }

    public func allCredentials() throws -> [SyncPSKCredential] {
        lock.lock()
        defer { lock.unlock() }
        return storage.map { SyncPSKCredential(identity: $0.key, psk: $0.value) }
            .sorted { $0.identity < $1.identity }
    }
}

// MARK: - Network.framework TLS 1.2 PSK & QUIC NWParameters Builder

/// Builds `Network.framework` `NWParameters` for SonoKeep Wi-Fi Sync with `includePeerToPeer = true`,
/// TLS 1.2 Pre-Shared Key authentication (`TLS_PSK_WITH_AES_256_GCM_SHA384` / `TLS_PSK_WITH_AES_128_GCM_SHA256`),
/// SKS2 binary framing, and QUIC transport support.
public enum SyncTLSConfiguration {
    /// IANA `TLS_PSK_WITH_AES_256_GCM_SHA384` (0x00A9).
    public static let cipherSuitePSK_AES256_GCM_SHA384 = tls_ciphersuite_t(rawValue: 0x00A9)!
    /// IANA `TLS_PSK_WITH_AES_128_GCM_SHA256` (0x00A8).
    public static let cipherSuitePSK_AES128_GCM_SHA256 = tls_ciphersuite_t(rawValue: 0x00A8)!

    /// Configures `sec_protocol_options_t` strictly for TLS 1.2 PSK with AES-GCM cipher suites.
    public static func configureTLS12PSK(
        _ secOptions: sec_protocol_options_t,
        credentials: [SyncPSKCredential]
    ) {
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(secOptions, cipherSuitePSK_AES256_GCM_SHA384)
        sec_protocol_options_append_tls_ciphersuite(secOptions, cipherSuitePSK_AES128_GCM_SHA256)

        for cred in credentials {
            let pskDispatch = makeDispatchData(from: cred.psk)
            let identityDispatch = makeDispatchData(from: Data(cred.identity.utf8))
            sec_protocol_options_add_pre_shared_key(secOptions, pskDispatch, identityDispatch)
        }
    }

    /// Builds client or single-peer TCP + TLS 1.2 PSK `NWParameters` with `includePeerToPeer = true`.
    public static func makeTCPParameters(
        psk: Data,
        identity: String,
        includeFramer: Bool = true
    ) -> NWParameters {
        makeServerTCPParameters(
            credentials: [SyncPSKCredential(identity: identity, psk: psk)],
            includeFramer: includeFramer
        )
    }

    /// Builds server TCP + TLS 1.2 PSK `NWParameters` accepting any registered paired peer credential.
    public static func makeServerTCPParameters(
        credentials: [SyncPSKCredential],
        includeFramer: Bool = true
    ) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        configureTLS12PSK(tlsOptions.securityProtocolOptions, credentials: credentials)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 15
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3

        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        params.includePeerToPeer = true

        if includeFramer {
            let framerOptions = NWProtocolFramer.Options(definition: SyncFramer.definition)
            params.defaultProtocolStack.applicationProtocols.insert(framerOptions, at: 0)
        }
        return params
    }

    /// Builds QUIC (`NWProtocolQUIC`) `NWParameters` with `includePeerToPeer = true` and SKS2 framing.
    ///
    /// Note: RFC 9001 mandates TLS 1.3 inside QUIC. We configure `NWProtocolQUIC.Options` with
    /// ALPN `"sonokeep-sync-v2"`, high stream flow-control windows, and optional custom verification/identity
    /// plus application-layer mutual HMAC authentication derived from `peerPSK` on stream 0.
    public static func makeQUICParameters(
        psk: Data,
        identity: String,
        includeFramer: Bool = true
    ) -> NWParameters {
        let quicOptions = NWProtocolQUIC.Options(alpn: [SyncWireConstants.quicALPN])
        quicOptions.direction = .bidirectional
        quicOptions.idleTimeout = 30_000
        quicOptions.initialMaxData = 16 * 1024 * 1024
        quicOptions.initialMaxStreamDataBidirectionalLocal = 4 * 1024 * 1024
        quicOptions.initialMaxStreamDataBidirectionalRemote = 4 * 1024 * 1024
        quicOptions.initialMaxStreamsBidirectional = 64

        let secOptions = quicOptions.securityProtocolOptions
        let pskDispatch = makeDispatchData(from: psk)
        let identityDispatch = makeDispatchData(from: Data(identity.utf8))
        sec_protocol_options_add_pre_shared_key(secOptions, pskDispatch, identityDispatch)

        let params = NWParameters(quic: quicOptions)
        params.includePeerToPeer = true

        if includeFramer {
            let framerOptions = NWProtocolFramer.Options(definition: SyncFramer.definition)
            params.defaultProtocolStack.applicationProtocols.insert(framerOptions, at: 0)
        }
        return params
    }

    /// Computes application-layer mutual PSK authentication tag used when verifying peers over QUIC streams.
    public static func computeMutualAuthTag(psk: Data, peerID: String, nonce: Data) -> Data {
        let key = SymmetricKey(data: psk)
        var material = Data("sonokeep-quic-auth-v2|".utf8)
        material.append(Data(peerID.utf8))
        material.append(0x7C)
        material.append(nonce)
        return Data(HMAC<SHA256>.authenticationCode(for: material, using: key))
    }

    internal static func makeDispatchData(from data: Data) -> dispatch_data_t {
        data.withUnsafeBytes { rawBuffer in
            let ptr = rawBuffer.baseAddress ?? UnsafeRawPointer(bitPattern: 0x1)!
            return DispatchData(bytes: UnsafeRawBufferPointer(start: ptr, count: rawBuffer.count)) as __DispatchData
        }
    }
}
