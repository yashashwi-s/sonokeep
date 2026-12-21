import Foundation
import Network
import SonoKeepCore

// MARK: - Bonjour Discovery (`_sonokeep-sync._tcp`, `includePeerToPeer = true`)

public struct SyncDiscoveredMac: Sendable, Hashable, Identifiable {
    public var id: String { peerID }
    public let peerID: String
    public let displayName: String
    public let endpoint: NWEndpoint
    public let txtRecords: [String: String]
    public let protocolVersion: Int
    public let isPairingOpen: Bool
    public let pairingPort: UInt16?

    public init(
        peerID: String,
        displayName: String,
        endpoint: NWEndpoint,
        txtRecords: [String: String]
    ) {
        self.peerID = peerID
        self.displayName = displayName
        self.endpoint = endpoint
        self.txtRecords = txtRecords
        self.protocolVersion = Int(txtRecords["ver"] ?? "") ?? Int(SyncWireConstants.protocolVersion)
        self.isPairingOpen = (txtRecords["pair"] == "1")
        if let rawPort = txtRecords["pairPort"], let parsed = UInt16(rawPort), parsed > 0 {
            self.pairingPort = parsed
        } else {
            self.pairingPort = nil
        }
    }

    /// Resolves the appropriate endpoint for the temporary single-use pairing listener:
    /// - Bonjour/AWDL `.service` endpoints redirect from `_sonokeep-sync._tcp` to `_sonokeep-pair._tcp`.
    /// - `.hostPort` endpoints substitute `pairingPort` when advertised in TXT.
    public var pairingEndpoint: NWEndpoint {
        switch endpoint {
        case .service(let name, let type, let domain, let interface):
            if type == SyncWireConstants.bonjourServiceType {
                return .service(
                    name: name,
                    type: SyncWireConstants.bonjourPairingServiceType,
                    domain: domain,
                    interface: interface
                )
            }
            return endpoint
        case .hostPort(let host, _):
            if let pairingPort, let nwPort = NWEndpoint.Port(rawValue: pairingPort) {
                return .hostPort(host: host, port: nwPort)
            }
            return endpoint
        default:
            return endpoint
        }
    }
}

/// Discovers Mac SonoKeep sync servers advertising `_sonokeep-sync._tcp` over LAN or direct peer-to-peer Wi-Fi.
public final class SyncPeerBrowser: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.browser", qos: .utility)
    private var browser: NWBrowser?
    private var discoveredByID: [String: SyncDiscoveredMac] = [:]
    private var continuations: [UUID: AsyncStream<[SyncDiscoveredMac]>.Continuation] = [:]

    public var onPeersChanged: (@Sendable ([SyncDiscoveredMac]) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public var discoveredPeers: [SyncDiscoveredMac] {
        lock.withLock {
            discoveredByID.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
    }

    public func peersStream() -> AsyncStream<[SyncDiscoveredMac]> {
        let id = UUID()
        return AsyncStream { continuation in
            let initial = lock.withLock { () -> [SyncDiscoveredMac] in
                continuations[id] = continuation
                return discoveredByID.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            }
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock {
                    _ = self?.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func start() {
        stop()
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: SyncWireConstants.bonjourServiceType,
            domain: "local."
        )
        let nwBrowser = NWBrowser(for: descriptor, using: params)
        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBrowseResults(results)
        }
        lock.withLock { browser = nwBrowser }
        nwBrowser.start(queue: queue)
    }

    public func stop() {
        let existing: NWBrowser? = lock.withLock {
            let b = browser
            browser = nil
            discoveredByID.removeAll()
            return b
        }
        existing?.cancel()
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var next: [String: SyncDiscoveredMac] = [:]
        for result in results {
            var txtMap: [String: String] = [:]
            if case .bonjour(let txt) = result.metadata {
                for key in ["ver", "id", "name", "pair", "pairPort", "caps"] {
                    if let val = txt.dictionary[key] {
                        txtMap[key] = val
                    }
                }
            }
            let serviceName: String
            if case .service(let name, _, _, _) = result.endpoint {
                serviceName = name
            } else {
                serviceName = txtMap["name"] ?? "Mac"
            }
            let peerID = txtMap["id"] ?? serviceName
            let displayName = txtMap["name"] ?? serviceName
            next[peerID] = SyncDiscoveredMac(
                peerID: peerID,
                displayName: displayName,
                endpoint: result.endpoint,
                txtRecords: txtMap
            )
        }

        let sorted = next.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let conts: [AsyncStream<[SyncDiscoveredMac]>.Continuation] = lock.withLock {
            discoveredByID = next
            return Array(continuations.values)
        }
        onPeersChanged?(sorted)
        for c in conts { c.yield(sorted) }
    }
}

// MARK: - Mac Server Handler Protocol

/// Delegate hooks implemented by the macOS host (`sync-mac`) so protocol transport, framing,
/// TLS 1.2 PSK authentication, and pairing stay 100% shared inside `SonoKeepSync`.
public protocol SyncServerHandler: Sendable {
    var serverPeerID: String { get }
    var serverDisplayName: String { get }
    var serverDeviceModel: String { get }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage
    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage
    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage
    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage
    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage
    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage
    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage
    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async
    func didPairPeer(_ result: SyncPairingResult) async

    // Wave N: StudioLink remote control/metering/handoff & SKS3 collector sidecar sync (defaulted for backward compatibility)
    func handleStudioLinkControl(_ command: StudioLinkControlCommand, fromPeerID: String) async throws -> StudioLinkMeterPayload?
    func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload
    func handleStudioLinkHandoff(_ payload: StudioLinkHandoffPayload, fromPeerID: String) async throws -> StudioLinkHandoffPayload
    func handleSidecarSync(_ bundle: SKS3SidecarBundle, fromPeerID: String) async throws -> SKS3SidecarBundle
}

public extension SyncServerHandler {
    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {}
    func didPairPeer(_ result: SyncPairingResult) async {}

    func handleStudioLinkControl(_ command: StudioLinkControlCommand, fromPeerID: String) async throws -> StudioLinkMeterPayload? {
        nil
    }

    func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload {
        StudioLinkMeterPayload()
    }

    func handleStudioLinkHandoff(_ payload: StudioLinkHandoffPayload, fromPeerID: String) async throws -> StudioLinkHandoffPayload {
        payload
    }

    func handleSidecarSync(_ bundle: SKS3SidecarBundle, fromPeerID: String) async throws -> SKS3SidecarBundle {
        SKS3SidecarBundle(originDeviceID: serverPeerID)
    }
}

// MARK: - Mac Server Listener (`SyncServerListener`)

/// Mac-side TLS 1.2 PSK server listener supporting:
/// - Authenticated sync connections from paired iPhone/iPad peers (`SyncPSKStore`)
/// - Ephemeral single-use 6-digit pairing sessions (`SyncPairingManager`)
/// - Bonjour `_sonokeep-sync._tcp` advertisement with `includePeerToPeer = true`
public actor SyncServerListener {
    private let handler: any SyncServerHandler
    private let pskStore: any SyncPSKStore
    public let pairingManager: SyncPairingManager
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.server", qos: .userInitiated)

    private var syncListener: NWListener?
    private var pairingListener: NWListener?
    private var advertiseBonjour: Bool = true
    private var activeConnections: [UUID: SyncFramedConnection] = [:]

    public private(set) var syncPort: UInt16?
    public private(set) var pairingPort: UInt16?

    public init(
        handler: any SyncServerHandler,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        pairingManager: SyncPairingManager? = nil
    ) {
        self.handler = handler
        self.pskStore = pskStore
        self.pairingManager = pairingManager ?? SyncPairingManager(pskStore: pskStore)
    }

    public static func makeBonjourTXTRecord(
        serverPeerID: String,
        serverDisplayName: String,
        pairingOpen: Bool,
        pairingPort: UInt16? = nil
    ) -> NWTXTRecord {
        var txt = NWTXTRecord()
        txt["ver"] = String(SyncWireConstants.protocolVersion)
        txt["id"] = serverPeerID
        txt["name"] = String(serverDisplayName.prefix(63))
        txt["pair"] = pairingOpen ? "1" : "0"
        if pairingOpen, let pairingPort, pairingPort > 0 {
            txt["pairPort"] = String(pairingPort)
        }
        txt["caps"] = "tcp-pool,quic,aac256"
        return txt
    }

    /// Starts (or reloads) the authenticated TLS 1.2 PSK sync listener for all currently paired peers.
    /// If no peers are paired yet, binds a placeholder random credential so the port is open and ready
    /// to reload automatically as soon as pairing succeeds.
    @discardableResult
    public func startSyncListener(advertiseBonjour: Bool = true) async throws -> UInt16 {
        self.advertiseBonjour = advertiseBonjour
        syncListener?.cancel()
        syncListener = nil
        syncPort = nil

        var credentials = try pskStore.allCredentials()
        if credentials.isEmpty {
            // Keep listener bindable before first device pairs (unknown clients still fail TLS-PSK handshake).
            credentials = [SyncPSKCredential(identity: "__sonokeep-unpaired__", psk: SyncPairingManager.generateRandomBytes(count: 32))]
        }

        let params = SyncTLSConfiguration.makeServerTCPParameters(credentials: credentials, includeFramer: true)
        let listener = try NWListener(using: params)
        if advertiseBonjour {
            let pairingOpen = pairingManager.activeSessionSnapshot() != nil
            listener.service = NWListener.Service(
                name: handler.serverDisplayName,
                type: SyncWireConstants.bonjourServiceType,
                txtRecord: Self.makeBonjourTXTRecord(
                    serverPeerID: handler.serverPeerID,
                    serverDisplayName: handler.serverDisplayName,
                    pairingOpen: pairingOpen,
                    pairingPort: pairingOpen ? self.pairingPort : nil
                )
            )
        }

        let port = try await SyncTransportBenchmark.startListenerAndGetPort(listener, queue: queue) { [weak self] conn in
            Task { await self?.acceptAuthenticatedConnection(conn) }
        }
        self.syncListener = listener
        self.syncPort = port.rawValue
        return port.rawValue
    }

    /// Opens a temporary single-use 6-digit pairing window (180s expiry, 5-attempt lockout) and
    /// starts an ephemeral TLS 1.2 PSK pairing listener derived from the 6-digit code.
    public func startPairingWindow(
        code: String? = nil,
        ttlSeconds: TimeInterval = SyncPairingManager.defaultTTLSeconds
    ) async throws -> (session: SyncPairingSessionSnapshot, pairingPort: UInt16) {
        stopPairingWindow()

        if syncListener == nil {
            _ = try await startSyncListener(advertiseBonjour: advertiseBonjour)
        }

        let snapshot = pairingManager.beginPairingSession(code: code, ttlSeconds: ttlSeconds)
        guard let ephemeralPSK = pairingManager.currentEphemeralPairingPSK() else {
            throw SyncPairingError.noActiveSession
        }

        let params = SyncTLSConfiguration.makeTCPParameters(
            psk: ephemeralPSK,
            identity: SyncPairingManager.ephemeralPSKIdentity,
            includeFramer: true
        )
        let listener = try NWListener(using: params)
        if advertiseBonjour {
            listener.service = NWListener.Service(
                name: handler.serverDisplayName,
                type: SyncWireConstants.bonjourPairingServiceType
            )
        }
        let port = try await SyncTransportBenchmark.startListenerAndGetPort(listener, queue: queue) { [weak self] conn in
            Task { await self?.acceptPairingConnection(conn) }
        }
        self.pairingListener = listener
        self.pairingPort = port.rawValue

        // Refresh Bonjour TXT record to advertise `pair=1` and `pairPort=<port>`
        if advertiseBonjour, let activeSync = syncListener {
            activeSync.service = NWListener.Service(
                name: handler.serverDisplayName,
                type: SyncWireConstants.bonjourServiceType,
                txtRecord: Self.makeBonjourTXTRecord(
                    serverPeerID: handler.serverPeerID,
                    serverDisplayName: handler.serverDisplayName,
                    pairingOpen: true,
                    pairingPort: port.rawValue
                )
            )
        }

        return (snapshot, port.rawValue)
    }

    public func stopPairingWindow() {
        pairingListener?.cancel()
        pairingListener = nil
        pairingPort = nil
        pairingManager.cancelActiveSession()

        if advertiseBonjour, let activeSync = syncListener {
            activeSync.service = NWListener.Service(
                name: handler.serverDisplayName,
                type: SyncWireConstants.bonjourServiceType,
                txtRecord: Self.makeBonjourTXTRecord(
                    serverPeerID: handler.serverPeerID,
                    serverDisplayName: handler.serverDisplayName,
                    pairingOpen: false
                )
            )
        }
    }

    public func stopAll() {
        stopPairingWindow()
        syncListener?.cancel()
        syncListener = nil
        syncPort = nil
        for conn in activeConnections.values {
            conn.close()
        }
        activeConnections.removeAll()
    }

    // MARK: - Connection Loops

    private func acceptPairingConnection(_ nwConn: NWConnection) async {
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        let connID = UUID()
        activeConnections[connID] = framed
        defer {
            framed.close()
            activeConnections.removeValue(forKey: connID)
        }

        do {
            try await framed.start()
            let frame = try await framed.receiveFrame()
            guard frame.header.msgType == .pairInit else {
                let err = SyncErrorMessage(code: .protocolViolation, message: "Expected pairInit on pairing listener.")
                try? await framed.send(try SyncFrame.json(msgType: .error, body: err))
                return
            }

            let initMsg = try frame.decodeJSON(SyncPairInitMessage.self)
            let currentSyncPort = syncPort ?? 0
            let (response, result) = try pairingManager.handlePairInit(
                initMsg,
                serverPeerID: handler.serverPeerID,
                serverDisplayName: handler.serverDisplayName,
                serverDeviceModel: handler.serverDeviceModel,
                syncPort: currentSyncPort
            )

            // Reload authenticated sync listener with the newly stored 256-bit persistent PSK
            // BEFORE returning pairComplete so the client can connect immediately.
            let reloadedPort = try await startSyncListener(advertiseBonjour: advertiseBonjour)
            let finalResponse = SyncPairCompleteMessage(
                serverPeerID: response.serverPeerID,
                serverDisplayName: response.serverDisplayName,
                serverDeviceModel: response.serverDeviceModel,
                serverEphemeralPublicKey: response.serverEphemeralPublicKey,
                serverNonce: response.serverNonce,
                serverProof: response.serverProof,
                syncPort: reloadedPort
            )
            try await framed.send(try SyncFrame.json(msgType: .pairComplete, body: finalResponse))

            // Invalidate pairing listener immediately (single-use 6-digit code)
            pairingListener?.cancel()
            pairingListener = nil
            pairingPort = nil
            await handler.didPairPeer(result)
        } catch let pairErr as SyncPairingError {
            let code: SyncErrorCode
            switch pairErr {
            case .expired: code = .pairingExpired
            case .lockedOut: code = .pairingLockedOut
            case .alreadyConsumed: code = .pairingAlreadyUsed
            case .invalidCode: code = .pairingInvalidCode
            default: code = .protocolViolation
            }
            let errMsg = SyncErrorMessage(code: code, message: pairErr.localizedDescription)
            try? await framed.send(try SyncFrame.json(msgType: .error, body: errMsg))
        } catch {
            let errMsg = SyncErrorMessage(code: .internalError, message: error.localizedDescription)
            try? await framed.send(try SyncFrame.json(msgType: .error, body: errMsg))
        }
    }

    private func acceptAuthenticatedConnection(_ nwConn: NWConnection) async {
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        let connID = UUID()
        activeConnections[connID] = framed
        defer {
            framed.close()
            activeConnections.removeValue(forKey: connID)
        }

        do {
            try await framed.start()
            var remotePeerID = "paired-peer"

            while true {
                let frame = try await framed.receiveFrame()
                let streamID = frame.header.streamID

                do {
                    switch frame.header.msgType {
                    case .hello:
                        let msg = try frame.decodeJSON(SyncHelloMessage.self)
                        remotePeerID = msg.peerID
                        let resp = try await handler.handleHello(msg, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .hello, streamID: streamID, body: resp))

                    case .scopeGet:
                        let msg = try frame.decodeJSON(SyncScopeGetMessage.self)
                        if !msg.peerID.isEmpty { remotePeerID = msg.peerID }
                        let resp = try await handler.handleScopeGet(msg, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .scopeGet, streamID: streamID, body: resp))

                    case .scopeUpdate:
                        let msg = try frame.decodeJSON(SyncScopeUpdateMessage.self)
                        if !msg.peerID.isEmpty { remotePeerID = msg.peerID }
                        let resp = try await handler.handleScopeUpdate(msg, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .scopeUpdate, streamID: streamID, body: resp))

                    case .changeLogReq:
                        let msg = try frame.decodeJSON(SyncChangeLogRequestMessage.self)
                        let resp = try await handler.handleChangeLog(msg, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .changeLogResp, streamID: streamID, body: resp))

                    case .mutationPush:
                        let msg = try frame.decodeJSON(SyncMutationPushMessage.self)
                        if !msg.originDeviceID.isEmpty { remotePeerID = msg.originDeviceID }
                        let ack = try await handler.handleMutationPush(msg, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .mutationAck, streamID: streamID, body: ack))

                    case .fileChunkReq:
                        let msg = try frame.decodeJSON(SyncFileChunkRequestMessage.self)
                        let resp = try await handler.handleFileChunk(msg, fromPeerID: remotePeerID)
                        try await framed.send(try resp.toFrame(streamID: streamID))

                    case .artworkReq:
                        let msg = try frame.decodeJSON(SyncArtworkRequestMessage.self)
                        let resp = try await handler.handleArtwork(msg, fromPeerID: remotePeerID)
                        try await framed.send(try resp.toFrame(streamID: streamID))

                    case .storageFull:
                        let msg = try frame.decodeJSON(SyncStorageFullMessage.self)
                        await handler.handleStorageFull(msg, fromPeerID: remotePeerID)

                    case .studioLinkControl:
                        let cmd = try frame.decodeJSON(StudioLinkControlCommand.self)
                        var meters = try await handler.handleStudioLinkControl(cmd, fromPeerID: remotePeerID) ?? StudioLinkMeterPayload()
                        if meters.controlAck == nil {
                            meters.controlAck = StudioLinkControlAck(accepted: true)
                        }
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkMeters, streamID: streamID, body: meters))

                    case .studioLinkMeters:
                        let meters = try await handler.handleStudioLinkMetersRequest(fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkMeters, streamID: streamID, body: meters))

                    case .studioLinkHandoff:
                        let payload = try frame.decodeJSON(StudioLinkHandoffPayload.self)
                        var resp = try await handler.handleStudioLinkHandoff(payload, fromPeerID: remotePeerID)
                        if resp.controlAck == nil {
                            resp.controlAck = StudioLinkControlAck(accepted: true)
                        }
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkHandoff, streamID: streamID, body: resp))

                    case .sidecarSync:
                        let bundle = try frame.decodeJSON(SKS3SidecarBundle.self)
                        if !bundle.originDeviceID.isEmpty { remotePeerID = bundle.originDeviceID }
                        let resp = try await handler.handleSidecarSync(bundle, fromPeerID: remotePeerID)
                        try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: resp))

                    default:
                        let err = SyncErrorMessage(code: .protocolViolation, message: "Unsupported message type \(frame.header.msgType).")
                        try await framed.send(try SyncFrame.json(msgType: .error, streamID: streamID, body: err))
                    }
                } catch let syncErr as SyncErrorMessage {
                    try await framed.send(try SyncFrame.json(msgType: .error, streamID: streamID, body: syncErr))
                } catch {
                    let err = SyncErrorMessage(code: .internalError, message: error.localizedDescription, retryable: true)
                    try await framed.send(try SyncFrame.json(msgType: .error, streamID: streamID, body: err))
                }
            }
        } catch SyncTransferError.connectionClosed {
            return
        } catch {
            return
        }
    }
}

// MARK: - iPhone/iPad Client Session (`SyncClientSession`)

/// Client-side TLS 1.2 PSK sync session used by iPhone and iPad (`sync-ios`) to pair with a Mac,
/// negotiate scope, fetch incremental `change_log` deltas, push idempotent mobile mutations,
/// pull deduplicated album artwork, and download audio files over `1...8` parallel TCP lanes.
public actor SyncClientSession {
    public let endpoint: NWEndpoint
    public let serverPeerID: String
    public let clientPeerID: String
    private let pskStore: any SyncPSKStore
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.client", qos: .userInitiated)

    private var controlConnection: SyncFramedConnection?
    private var dataPool: SyncParallelTCPPool?
    private var activePSK: Data?

    public init(
        endpoint: NWEndpoint,
        serverPeerID: String,
        clientPeerID: String,
        pskStore: any SyncPSKStore = SyncKeychainStore()
    ) {
        self.endpoint = endpoint
        self.serverPeerID = serverPeerID
        self.clientPeerID = clientPeerID
        self.pskStore = pskStore
    }

    /// Performs the 6-digit single-use pairing handshake over ephemeral TLS 1.2 PSK + X25519
    /// and stores the resulting fresh 256-bit persistent PSK in `pskStore`.
    ///
    /// If `pairingEndpoint` is a Bonjour `_sonokeep-sync._tcp` service endpoint (such as
    /// `discoveredMac.endpoint`), this automatically targets the Mac's isolated `_sonokeep-pair._tcp`
    /// Bonjour pairing service so LAN and peer-to-peer Wi-Fi (AWDL) pairing work out of the box
    /// without sharing the authenticated sync listener's PSK set.
    public static func pair(
        with pairingEndpoint: NWEndpoint,
        sixDigitCode: String,
        clientPeerID: String,
        clientDisplayName: String,
        clientDeviceModel: String,
        pskStore: any SyncPSKStore = SyncKeychainStore()
    ) async throws -> SyncPairingResult {
        let resolvedEndpoint: NWEndpoint
        if case .service(let name, let type, let domain, let interface) = pairingEndpoint,
           type == SyncWireConstants.bonjourServiceType {
            resolvedEndpoint = .service(
                name: name,
                type: SyncWireConstants.bonjourPairingServiceType,
                domain: domain,
                interface: interface
            )
        } else {
            resolvedEndpoint = pairingEndpoint
        }

        let handshake = SyncPairingManager.ClientHandshake(
            sixDigitCode: sixDigitCode,
            clientPeerID: clientPeerID,
            clientDisplayName: clientDisplayName,
            clientDeviceModel: clientDeviceModel
        )
        let params = SyncTLSConfiguration.makeTCPParameters(
            psk: handshake.ephemeralPSK,
            identity: SyncPairingManager.ephemeralPSKIdentity,
            includeFramer: true
        )
        let queue = DispatchQueue(label: "audio.sonokeep.sync.pairclient", qos: .userInitiated)
        let nwConn = NWConnection(to: resolvedEndpoint, using: params)
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        defer { framed.close() }

        try await framed.start()
        let initMsg = handshake.makePairInitMessage()
        let respFrame = try await framed.request(try SyncFrame.json(msgType: .pairInit, body: initMsg))
        guard respFrame.header.msgType == .pairComplete else {
            throw SyncTransferError.unexpectedResponse(respFrame.header.msgType)
        }
        let completeMsg = try respFrame.decodeJSON(SyncPairCompleteMessage.self)
        return try handshake.complete(with: completeMsg, pskStore: pskStore)
    }

    /// Convenience pairing overload accepting a `SyncDiscoveredMac` from `SyncPeerBrowser`.
    public static func pair(
        with discoveredMac: SyncDiscoveredMac,
        sixDigitCode: String,
        clientPeerID: String,
        clientDisplayName: String,
        clientDeviceModel: String,
        pskStore: any SyncPSKStore = SyncKeychainStore()
    ) async throws -> SyncPairingResult {
        try await pair(
            with: discoveredMac.pairingEndpoint,
            sixDigitCode: sixDigitCode,
            clientPeerID: clientPeerID,
            clientDisplayName: clientDisplayName,
            clientDeviceModel: clientDeviceModel,
            pskStore: pskStore
        )
    }

    /// Connects the authenticated TLS 1.2 PSK control lane using the persistent 256-bit PSK from Keychain.
    public func connect(timeoutSeconds: TimeInterval = 15.0) async throws {
        guard controlConnection == nil else { return }
        guard let psk = try pskStore.loadPSK(forPeerID: serverPeerID) else {
            throw SyncErrorMessage(code: .unauthorized, message: "No stored PSK for Mac peer \(serverPeerID). Pair device first.")
        }
        let params = SyncTLSConfiguration.makeTCPParameters(psk: psk, identity: clientPeerID, includeFramer: true)
        let nwConn = NWConnection(to: endpoint, using: params)
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        try await framed.start(timeoutSeconds: timeoutSeconds)
        self.controlConnection = framed
        self.activePSK = psk
    }

    public func disconnect() async {
        controlConnection?.close()
        controlConnection = nil
        await dataPool?.close()
        dataPool = nil
        activePSK = nil
    }

    public func hello(_ local: SyncHelloMessage) async throws -> SyncHelloMessage {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .hello, body: local))
        guard resp.header.msgType == .hello else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncHelloMessage.self)
    }

    public func getScope() async throws -> SyncScopeResponseMessage {
        let conn = try requireControlConnection()
        let req = SyncScopeGetMessage(peerID: clientPeerID)
        let resp = try await conn.request(try SyncFrame.json(msgType: .scopeGet, body: req))
        guard resp.header.msgType == .scopeGet else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncScopeResponseMessage.self)
    }

    public func updateScope(_ scope: SyncScopeConfiguration) async throws -> SyncScopeResponseMessage {
        let conn = try requireControlConnection()
        let req = SyncScopeUpdateMessage(peerID: clientPeerID, scope: scope)
        let resp = try await conn.request(try SyncFrame.json(msgType: .scopeUpdate, body: req))
        guard resp.header.msgType == .scopeUpdate else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncScopeResponseMessage.self)
    }

    public func fetchChangeLog(afterSeq: Int64, limit: Int = 2000) async throws -> SyncChangeLogResponseMessage {
        let conn = try requireControlConnection()
        let req = SyncChangeLogRequestMessage(afterSeq: afterSeq, limit: limit)
        let resp = try await conn.request(try SyncFrame.json(msgType: .changeLogReq, body: req))
        guard resp.header.msgType == .changeLogResp else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncChangeLogResponseMessage.self)
    }

    public func pushMutations(_ push: SyncMutationPushMessage) async throws -> SyncMutationAckMessage {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .mutationPush, body: push))
        guard resp.header.msgType == .mutationAck else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncMutationAckMessage.self)
    }

    public func fetchArtwork(sha256: String) async throws -> SyncArtworkResponseMessage {
        let conn = try requireControlConnection()
        let req = SyncArtworkRequestMessage(artworkSHA256: sha256)
        let resp = try await conn.request(try SyncFrame.json(msgType: .artworkReq, body: req))
        guard resp.header.msgType == .artworkResp else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try SyncArtworkResponseMessage.fromFrame(resp)
    }

    public func sendStorageFull(_ notice: SyncStorageFullMessage) async throws {
        let conn = try requireControlConnection()
        try await conn.send(try SyncFrame.json(msgType: .storageFull, body: notice))
    }

    /// Decodes a `StudioLinkControlAck` from a StudioLink control/handoff response frame.
    /// Keeps backward compatibility with legacy servers returning empty payloads or payloads without an explicit `controlAck`.
    public static func decodeStudioLinkControlAck(from frame: SyncFrame) throws -> StudioLinkControlAck {
        if frame.payload.isEmpty {
            return StudioLinkControlAck(accepted: true)
        }
        if let directAck = try? frame.decodeJSON(StudioLinkControlAck.self) {
            return directAck
        }
        if frame.header.msgType == .studioLinkHandoff,
           let handoff = try? frame.decodeJSON(StudioLinkHandoffPayload.self) {
            return handoff.controlAck ?? StudioLinkControlAck(accepted: true)
        }
        if let meters = try? frame.decodeJSON(StudioLinkMeterPayload.self) {
            return meters.controlAck ?? StudioLinkControlAck(accepted: true)
        }
        return try frame.decodeJSON(StudioLinkControlAck.self)
    }

    public func sendStudioLinkControl(_ command: StudioLinkControlCommand) async throws -> StudioLinkMeterPayload {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .studioLinkControl, body: command))
        guard resp.header.msgType == .studioLinkMeters || resp.header.msgType == .studioLinkControl else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        if resp.payload.isEmpty {
            return StudioLinkMeterPayload(controlAck: StudioLinkControlAck(accepted: true))
        }
        if let directAck = try? resp.decodeJSON(StudioLinkControlAck.self) {
            return StudioLinkMeterPayload(controlAck: directAck)
        }
        var meters = try resp.decodeJSON(StudioLinkMeterPayload.self)
        if meters.controlAck == nil {
            meters.controlAck = StudioLinkControlAck(accepted: true)
        }
        return meters
    }

    /// Sends a StudioLink control command and returns its explicit `StudioLinkControlAck` (defaulting to accepted on legacy servers).
    public func sendStudioLinkControlAck(_ command: StudioLinkControlCommand) async throws -> StudioLinkControlAck {
        let meters = try await sendStudioLinkControl(command)
        return meters.controlAck ?? StudioLinkControlAck(accepted: true)
    }

    public func requestStudioLinkMeters() async throws -> StudioLinkMeterPayload {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame(msgType: .studioLinkMeters, payload: Data()))
        guard resp.header.msgType == .studioLinkMeters else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(StudioLinkMeterPayload.self)
    }

    public func sendStudioLinkHandoff(_ payload: StudioLinkHandoffPayload) async throws -> StudioLinkHandoffPayload {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .studioLinkHandoff, body: payload))
        guard resp.header.msgType == .studioLinkHandoff else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        if resp.payload.isEmpty {
            return StudioLinkHandoffPayload(controlAck: StudioLinkControlAck(accepted: true))
        }
        if var handoff = try? resp.decodeJSON(StudioLinkHandoffPayload.self) {
            if handoff.controlAck == nil {
                handoff.controlAck = StudioLinkControlAck(accepted: true)
            }
            return handoff
        }
        let ack = try resp.decodeJSON(StudioLinkControlAck.self)
        return StudioLinkHandoffPayload(controlAck: ack)
    }

    /// Sends a StudioLink handoff payload and returns its explicit `StudioLinkControlAck` (defaulting to accepted on legacy servers).
    public func sendStudioLinkHandoffAck(_ payload: StudioLinkHandoffPayload) async throws -> StudioLinkControlAck {
        let handoff = try await sendStudioLinkHandoff(payload)
        return handoff.controlAck ?? StudioLinkControlAck(accepted: true)
    }

    public func syncSidecarBundle(_ bundle: SKS3SidecarBundle) async throws -> SKS3SidecarBundle {
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .sidecarSync, body: bundle))
        guard resp.header.msgType == .sidecarSync else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SKS3SidecarBundle.self)
    }

    /// Downloads a track audio file over `1...8` parallel TLS 1.2 PSK TCP lanes with `.skpart` resume,
    /// chunk & whole-file SHA-256 verification, and graceful `storageFull` pause notification.
    public func downloadFile(
        contentSHA256: String,
        preferAAC256: Bool = false,
        stagingDirectory: URL,
        destinationURL: URL,
        dataLaneCount: Int = 4,
        chunkSize: Int = SyncWireConstants.defaultChunkSize,
        safetyReserveBytes: Int64 = ResumableFileWriter.defaultSafetyReserveBytes,
        availableBytesProvider: (@Sendable () -> Int64?)? = nil,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        let resolvedPSK: Data?
        if let activePSK {
            resolvedPSK = activePSK
        } else {
            resolvedPSK = try pskStore.loadPSK(forPeerID: serverPeerID)
        }
        guard let psk = resolvedPSK else {
            throw SyncErrorMessage(code: .unauthorized, message: "No stored PSK for Mac peer \(serverPeerID).")
        }
        let clampedLanes = max(1, min(8, dataLaneCount))
        let pool: SyncParallelTCPPool
        if let existing = dataPool, existing.laneCount == clampedLanes {
            pool = existing
        } else {
            await dataPool?.close()
            let created = SyncParallelTCPPool(endpoint: endpoint, psk: psk, identity: clientPeerID, laneCount: clampedLanes)
            try await created.open()
            dataPool = created
            pool = created
        }

        return try await pool.downloadFile(
            contentSHA256: contentSHA256,
            preferAAC256: preferAAC256,
            stagingDirectory: stagingDirectory,
            destinationURL: destinationURL,
            chunkSize: chunkSize,
            safetyReserveBytes: safetyReserveBytes,
            availableBytesProvider: availableBytesProvider,
            onStorageFull: { [weak self] notice in
                try? await self?.sendStorageFull(notice)
            },
            progress: progress
        )
    }

    private func requireControlConnection() throws -> SyncFramedConnection {
        guard let conn = controlConnection else {
            throw SyncTransferError.connectionClosed
        }
        return conn
    }
}
