import Foundation
import SonoKeepCore
public struct SyncPairingSessionSnapshot: Sendable { public let sessionID = UUID(); public let code = "000000"; public let createdAt = Date(); public let expiresAt = Date() }
public actor SyncPairingManager { public static let codeLength = 6; public static func deriveEphemeralPairingPSK(fromSixDigitCode: String) -> Data { Data() }; public static let defaultTTLSeconds: TimeInterval = 180; public init() {} }
public typealias SyncKeychainStore = InMemorySyncPSKStore
public actor SyncServerListener {
    public var syncPort: UInt16?
    public var isPairingWindowOpen: Bool { false }
    public let pairingManager = SyncPairingManager()
    let h: any SyncServerHandler
    public init(handler: any SyncServerHandler, pskStore: any SyncPSKStore) { h = handler }
    public func startSyncListener(advertiseBonjour: Bool = true) async throws -> UInt16 { let p = LabNet.shared.add(h); syncPort = p; return p }
    public func startPairingWindow(code: String? = nil, ttlSeconds: TimeInterval = 180) async throws -> (SyncPairingSessionSnapshot, UInt16) { (SyncPairingSessionSnapshot(), LabNet.shared.add(h)) }
    public func stopPairingWindow() async {}
    public func stopAll() async {}
    public func revokePeer(_ id: String, advertiseBonjour: Bool) async throws -> UInt16 { 1 }
}
