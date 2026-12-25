import Foundation
import SonoKeepCore
public struct SyncPairingSessionSnapshot: Sendable { public let sessionID = UUID(); public let code = "000000"; public let createdAt = Date(); public let expiresAt = Date() }
public actor SyncPairingManager { public static let defaultTTLSeconds: TimeInterval = 180; public init() {} }
public typealias SyncKeychainStore = InMemorySyncPSKStore
public actor SyncServerListener {
    public var syncPort: UInt16? { 1 }
    public var isPairingWindowOpen: Bool { false }
    public let pairingManager = SyncPairingManager()
    public init(handler: any SyncServerHandler, pskStore: any SyncPSKStore) {}
    public func startSyncListener(advertiseBonjour: Bool = true) async throws -> UInt16 { 1 }
    public func startPairingWindow(code: String? = nil, ttlSeconds: TimeInterval) async throws -> (SyncPairingSessionSnapshot, UInt16) { (SyncPairingSessionSnapshot(), 1) }
    public func stopPairingWindow() async {}
    public func stopAll() async {}
    public func revokePeer(_ id: String, advertiseBonjour: Bool) async throws -> UInt16 { 1 }
}
