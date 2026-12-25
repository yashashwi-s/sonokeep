import Foundation
import SonoKeepCore
public enum NWEndpoint: Sendable, Hashable {
    public enum IPv4: Sendable, Hashable { case loopback }
    public enum Host: Sendable, Hashable, ExpressibleByStringLiteral { public init(stringLiteral: String) { self = .ipv4(.loopback) }; case ipv4(IPv4) }
    public struct Port: Sendable, Hashable, ExpressibleByIntegerLiteral { public let rawValue: UInt16; public init?(rawValue: UInt16) { self.rawValue = rawValue }; public init(integerLiteral v: UInt16) { rawValue = v } }
    case hostPort(host: Host, port: Port)
    case service(name: String, type: String, domain: String, interface: Int?)
}
public final class LabNet: @unchecked Sendable {
    public static let shared = LabNet()
    let lock = NSLock(); var next: UInt16 = 1000; var handlers: [UInt16: any SyncServerHandler] = [:]
    /// Breaks a request when it returns true.
    public var breaks: (@Sendable (SyncMessageType) -> Bool)?
    func add(_ h: any SyncServerHandler) -> UInt16 { lock.withLock { next += 1; handlers[next] = h; return next } }
    func handler(_ e: NWEndpoint) -> any SyncServerHandler { guard case .hostPort(_, let p) = e else { fatalError() }; return lock.withLock { handlers[p.rawValue]! } }
}
public struct NWParameters { let identity: String }
struct NWConnection { let to: NWEndpoint; let peer: String; init(to: NWEndpoint, using: NWParameters) { self.to = to; peer = using.identity } }
enum SyncTLSConfiguration {
    static func makeTCPParameters(psk: Data, identity: String, includeFramer: Bool) -> NWParameters { NWParameters(identity: identity) }
    static func exportTLSChannelBindingSecret(from: NWConnection) -> Data? { nil }
    static func computePeerBindingProof(psk: Data, peerID: String, channelSecret: Data) -> Data { Data() }
}
public final class SyncFramedConnection: @unchecked Sendable {
    let connection: NWConnection
    let h: any SyncServerHandler
    private let lock = NSLock(); private var closed = false
    init(connection: NWConnection, queue: DispatchQueue) { self.connection = connection; h = LabNet.shared.handler(connection.to) }
    func start(timeoutSeconds: TimeInterval = 15) async throws {}
    func close() { lock.withLock { closed = true } }
    func send(_ f: SyncFrame) async throws { _ = try await request(f) }
    func request(_ f: SyncFrame) async throws -> SyncFrame {
        if LabNet.shared.breaks?(f.header.msgType) == true { close() }
        if lock.withLock({ closed }) { throw SyncTransferError.connectionClosed }
        do {
            let answer = try await reply(f)
            if LabNet.shared.breaks?(f.header.msgType) == true { close(); throw SyncTransferError.connectionClosed }
            return answer
        } catch let e as SyncTransferError where e == .connectionClosed { throw e }
        catch { throw SyncTransferError.remoteError(error as? SyncErrorMessage ?? SyncErrorMessage(code: .internalError, message: "\(error)", retryable: true)) }
    }
    private func reply(_ f: SyncFrame) async throws -> SyncFrame {
        let p = connection.peer
        switch f.header.msgType {
        case .hello: return try .json(msgType: .hello, body: await h.handleHello(f.decodeJSON(SyncHelloMessage.self), fromPeerID: p))
        case .scopeGet: return try .json(msgType: .scopeGet, body: await h.handleScopeGet(f.decodeJSON(SyncScopeGetMessage.self), fromPeerID: p))
        case .scopeUpdate: return try .json(msgType: .scopeUpdate, body: await h.handleScopeUpdate(f.decodeJSON(SyncScopeUpdateMessage.self), fromPeerID: p))
        case .changeLogReq: return try .json(msgType: .changeLogResp, body: await h.handleChangeLog(f.decodeJSON(SyncChangeLogRequestMessage.self), fromPeerID: p))
        case .mutationPush: return try .json(msgType: .mutationAck, body: await h.handleMutationPush(f.decodeJSON(SyncMutationPushMessage.self), fromPeerID: p))
        case .fileChunkReq: return try await h.handleFileChunk(f.decodeJSON(SyncFileChunkRequestMessage.self), fromPeerID: p).toFrame()
        case .artworkReq: return try await h.handleArtwork(f.decodeJSON(SyncArtworkRequestMessage.self), fromPeerID: p).toFrame()
        case .storageFull: await h.handleStorageFull(try f.decodeJSON(SyncStorageFullMessage.self), fromPeerID: p); return f
        case .sidecarSync: return try .json(msgType: .sidecarSync, body: await h.handleSidecarSync(f.decodeJSON(SKS3SidecarBundle.self), fromPeerID: p))
        default: throw SyncErrorMessage(code: .protocolViolation, message: "lab")
        }
    }
}
public final class SyncPeerBrowser: @unchecked Sendable {
    public var onPeersChanged: (@Sendable ([SyncDiscoveredMac]) -> Void)?
    public init() {}
    public var discoveredPeers: [SyncDiscoveredMac] { [] }
    public func start() {}
    public func stop() {}
}
