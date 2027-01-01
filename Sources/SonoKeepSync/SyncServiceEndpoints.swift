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
    /// Another one each time "Sync Now" is pressed on the Mac.
    public var wish: String? { txtRecords["wish"] }

    /// Everybody on the network can read the announcement, so the device is only named in a way that itself recognises.
    static func makeWish(forPeer peerID: String) -> String {
        let number = String(UUID().uuidString.prefix(8))
        return "\(number).\(mark(ofPeer: peerID, number: number))"
    }

    private static func mark(ofPeer peerID: String, number: some StringProtocol) -> String {
        String(SyncSHA256.hashData(Data("\(number)|\(peerID)".utf8)).prefix(8))
    }

    /// Whether "Sync Now" was pressed beside this device and not beside another one.
    public func isWish(forPeer peerID: String) -> Bool {
        guard let parts = wish?.split(separator: ".", maxSplits: 1), let number = parts.first else { return false }
        return parts.count == 1 || parts[1] == Self.mark(ofPeer: peerID, number: number)
    }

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

    private var _onPeersChanged: (@Sendable ([SyncDiscoveredMac]) -> Void)?
    private var _onAccessDenied: (@Sendable (Bool) -> Void)?

    public var onPeersChanged: (@Sendable ([SyncDiscoveredMac]) -> Void)? {
        get { lock.withLock { _onPeersChanged } }
        set { lock.withLock { _onPeersChanged = newValue } }
    }
    /// `true` when the system does not let this app look around the local network, `false` once it does.
    public var onAccessDenied: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { _onAccessDenied } }
        set { lock.withLock { _onAccessDenied = newValue } }
    }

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
        nwBrowser.stateUpdateHandler = { [weak self, weak nwBrowser] state in
            guard let self, let nwBrowser else { return }
            switch state {
            case .ready:
                let callback = self.onAccessDenied
                callback?(false)
            case .waiting(let error):
                // kDNSServiceErr_PolicyDenied: Local Network is turned off for this app in Settings.
                if case .dns(let code) = error, code == -65570 {
                    let callback = self.onAccessDenied
                    callback?(true)
                }
            default:
                break
            }
            // A failed browser never recovers, for example after the app was suspended.
            guard case .failed = state else { return }
            self.queue.asyncAfter(deadline: .now() + 1) { [weak self, weak nwBrowser] in
                guard let self, let nwBrowser, self.lock.withLock({ self.browser === nwBrowser }) else { return }
                self.start()
            }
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
                for key in ["ver", "id", "name", "pair", "pairPort", "caps", "wish"] {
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
        let (conts, callback) = lock.withLock { () -> ([AsyncStream<[SyncDiscoveredMac]>.Continuation], (@Sendable ([SyncDiscoveredMac]) -> Void)?) in
            discoveredByID = next
            return (Array(continuations.values), _onPeersChanged)
        }
        callback?(sorted)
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
        StudioLinkMeterPayload(
            controlAck: StudioLinkControlAck(
                accepted: false,
                errorMessage: "Studio Link handler unavailable."
            )
        )
    }

    func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload {
        StudioLinkMeterPayload()
    }

    func handleStudioLinkHandoff(_ payload: StudioLinkHandoffPayload, fromPeerID: String) async throws -> StudioLinkHandoffPayload {
        StudioLinkHandoffPayload(
            originDeviceName: serverDisplayName,
            controlAck: StudioLinkControlAck(
                accepted: false,
                errorMessage: "Studio Link handler unavailable."
            )
        )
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
    public var maxSidecarResponsePageBytes: Int
    /// Called when macOS ends the running sync listener, for example because the network went away.
    private let onUnexpectedStop: (@Sendable (Error) -> Void)?
    private let queue = DispatchQueue(label: "audio.sonokeep.sync.server", qos: .userInitiated)

    private var syncListener: NWListener?
    private var pairingListener: NWListener?
    private var advertiseBonjour: Bool = true
    /// Announced for "Sync Now", so that a phone nearby can tell it from other changes.
    private var wish: String?
    /// The name the network gave the sync service: "Mac (2)" when another Mac there has the same name.
    private var registeredName: String?
    private var activeConnections: [UUID: SyncFramedConnection] = [:]
    /// Which peer each connection belongs to, once known (pairing connections use the pairing identity).
    private var connectionPeerIDs: [UUID: String] = [:]
    /// The pairing window that is being opened, see `startPairingWindow`.
    private var openingPairingWindow: Task<Void, Never>?
    /// Pairing connections whose TLS handshake has not finished yet.
    private var pendingPairingHandshakes: Set<UUID> = []
    /// Bumped when a peer is unpaired, so a connection accepted under the old keys is refused.
    private var credentialRevision: UInt64 = 0

    public private(set) var syncPort: UInt16?
    public private(set) var pairingPort: UInt16?

    public init(
        handler: any SyncServerHandler,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        pairingManager: SyncPairingManager? = nil,
        maxSidecarResponsePageBytes: Int = 4 * 1024 * 1024,
        onUnexpectedStop: (@Sendable (Error) -> Void)? = nil
    ) {
        self.handler = handler
        self.onUnexpectedStop = onUnexpectedStop
        self.pskStore = pskStore
        self.pairingManager = pairingManager ?? SyncPairingManager(pskStore: pskStore)
        self.maxSidecarResponsePageBytes = max(256, maxSidecarResponsePageBytes)
    }

    public static func makeBonjourTXTRecord(
        serverPeerID: String,
        serverDisplayName: String,
        pairingOpen: Bool,
        pairingPort: UInt16? = nil,
        wish: String? = nil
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
        if let wish { txt["wish"] = wish }
        return txt
    }

    /// Starts (or reloads) the authenticated TLS 1.2 PSK sync listener for all currently paired peers.
    /// If no peers are paired yet, binds a placeholder random credential so the port is open and ready
    /// to reload automatically as soon as pairing succeeds.
    @discardableResult
    public func startSyncListener(advertiseBonjour: Bool = true, asksPeer: String? = nil) async throws -> UInt16 {
        self.advertiseBonjour = advertiseBonjour
        if let asksPeer { wish = SyncDiscoveredMac.makeWish(forPeer: asksPeer) }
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
                    pairingPort: pairingOpen ? self.pairingPort : nil,
                    wish: wish
                )
            )
        }

        listener.serviceRegistrationUpdateHandler = { @Sendable [weak self] change in
            guard case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint else { return }
            Task { await self?.syncServiceWasRegistered(as: name) }
        }

        let revision = credentialRevision
        let listenerID = ObjectIdentifier(listener)
        let port = try await SyncTransportBenchmark.startListenerAndGetPort(
            listener,
            queue: queue,
            onConnection: { [weak self] conn in
                Task { await self?.acceptAuthenticatedConnection(conn, revision: revision) }
            },
            onUnexpectedStop: { [weak self] error in
                Task { await self?.syncListenerDidStop(listenerID, error: error) }
            }
        )
        // It can fail between its start and here, where nobody would notice.
        if case .failed(let error) = listener.state {
            listener.cancel()
            throw SyncTransferError.connectionFailed(error.localizedDescription)
        }
        // Another start may have finished meanwhile; only one listener may advertise this Mac.
        syncListener?.cancel()
        self.syncListener = listener
        self.syncPort = port.rawValue
        return port.rawValue
    }

    /// A phone looks for the pairing service under the name it sees. Under the Mac's own name it would find nothing, or the
    /// other Mac.
    func syncServiceWasRegistered(as name: String) {
        registeredName = name
        guard advertiseBonjour, let pairingListener, pairingListener.service?.name != name else { return }
        pairingListener.service = NWListener.Service(name: name, type: SyncWireConstants.bonjourPairingServiceType)
    }

    /// Open connections stay: a transfer that still works may finish.
    private func syncListenerDidStop(_ listenerID: ObjectIdentifier, error: Error) {
        guard let stopped = syncListener, ObjectIdentifier(stopped) == listenerID else { return }
        stopped.cancel()
        syncListener = nil
        syncPort = nil
        onUnexpectedStop?(error)
    }

    /// Does what happens when macOS ends the running listener.
    public func endSyncListenerForTesting(_ error: Error) {
        guard let syncListener else { return }
        syncListenerDidStop(ObjectIdentifier(syncListener), error: error)
    }

    /// Cuts off a peer whose key was just deleted: closes its open connections, then reloads the listener without it.
    /// Connections that have not identified themselves yet are closed as well; a paired device simply reconnects.
    @discardableResult
    public func revokePeer(_ peerID: String, advertiseBonjour: Bool = true) async throws -> UInt16 {
        syncListener?.cancel()
        closeConnections(ofPeer: peerID)
        return try await startSyncListener(advertiseBonjour: advertiseBonjour)
    }

    /// The first half of `revokePeer`, for a listener that is not running but may still have open connections.
    public func closeConnections(ofPeer peerID: String) {
        credentialRevision &+= 1
        for (connID, conn) in activeConnections {
            let owner = connectionPeerIDs[connID]
            if owner == nil || owner == peerID {
                conn.close()
            }
        }
    }

    var pairingServiceName: String? { pairingListener?.service?.name }

    /// `true` while a 6-digit pairing window is accepting connections.
    public var isPairingWindowOpen: Bool {
        pairingListener != nil
    }

    /// Opens a temporary single-use 6-digit pairing window (180s expiry, 5-attempt lockout) and
    /// starts an ephemeral TLS 1.2 PSK pairing listener derived from the 6-digit code.
    /// A second call waits for the first and then closes its window. When both ran at once, one listener stayed open for good.
    public func startPairingWindow(
        code: String? = nil,
        ttlSeconds: TimeInterval = SyncPairingManager.defaultTTLSeconds
    ) async throws -> (session: SyncPairingSessionSnapshot, pairingPort: UInt16) {
        let earlier = openingPairingWindow
        let opening = Task {
            await earlier?.value
            return try await openPairingWindow(code: code, ttlSeconds: ttlSeconds)
        }
        openingPairingWindow = Task { _ = try? await opening.value }
        return try await opening.value
    }

    private func openPairingWindow(
        code: String?, ttlSeconds: TimeInterval
    ) async throws -> (session: SyncPairingSessionSnapshot, pairingPort: UInt16) {
        stopPairingWindow()
        pendingPairingHandshakes.removeAll()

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
                name: registeredName ?? handler.serverDisplayName,
                type: SyncWireConstants.bonjourPairingServiceType
            )
        }
        let port = try await SyncTransportBenchmark.startListenerAndGetPort(listener, queue: queue) { [weak self] conn in
            Task { await self?.acceptPairingConnection(conn) }
        }
        self.pairingListener = listener
        self.pairingPort = port.rawValue
        if let registeredName { syncServiceWasRegistered(as: registeredName) }

        // Refresh Bonjour TXT record to advertise `pair=1` and `pairPort=<port>`
        if advertiseBonjour, let activeSync = syncListener {
            activeSync.service = NWListener.Service(
                name: handler.serverDisplayName,
                type: SyncWireConstants.bonjourServiceType,
                txtRecord: Self.makeBonjourTXTRecord(
                    serverPeerID: handler.serverPeerID,
                    serverDisplayName: handler.serverDisplayName,
                    pairingOpen: true,
                    pairingPort: port.rawValue,
                    wish: wish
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
                    pairingOpen: false,
                    wish: wish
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
        // The 6-digit code is the TLS key, so a wrong guess already fails in the handshake. Unfinished handshakes
        // count against the limit too, so a burst of parallel guesses cannot get past it.
        guard let session = pairingManager.activeSessionSnapshot(),
              pendingPairingHandshakes.count < session.remainingAttempts else {
            nwConn.cancel()
            return
        }
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        let connID = UUID()
        activeConnections[connID] = framed
        connectionPeerIDs[connID] = SyncPairingManager.ephemeralPSKIdentity
        pendingPairingHandshakes.insert(connID)
        defer {
            framed.close()
            activeConnections.removeValue(forKey: connID)
            connectionPeerIDs.removeValue(forKey: connID)
        }

        do {
            try await framed.start()
            pendingPairingHandshakes.remove(connID)
        } catch {
            pendingPairingHandshakes.remove(connID)
            if pairingManager.recordFailedHandshake(sessionID: session.sessionID) {
                stopPairingWindow()
            }
            return
        }

        do {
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
            // The phone may start its first sync the moment it gets the reply, so its record must exist by then.
            await handler.didPairPeer(result)
            try await framed.send(try SyncFrame.json(msgType: .pairComplete, body: finalResponse))

            // Invalidate pairing listener immediately (single-use 6-digit code)
            pairingListener?.cancel()
            pairingListener = nil
            pairingPort = nil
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

    private func acceptAuthenticatedConnection(_ nwConn: NWConnection, revision: UInt64) async {
        guard revision == credentialRevision else {
            nwConn.cancel()
            return
        }
        let framed = SyncFramedConnection(connection: nwConn, queue: queue)
        let connID = UUID()
        activeConnections[connID] = framed
        defer {
            framed.close()
            activeConnections.removeValue(forKey: connID)
            connectionPeerIDs.removeValue(forKey: connID)
        }

        do {
            try await framed.start()

            let tlsIdentities = SyncTLSConfiguration.extractPSKIdentities(from: nwConn)
            let initialCredentials = (try? pskStore.allCredentials()) ?? []
            var authenticatedPeerID: String? = SyncTLSConfiguration.resolveUnambiguousPeerID(
                tlsIdentities: tlsIdentities,
                registeredCredentials: initialCredentials
            )
            connectionPeerIDs[connID] = authenticatedPeerID
            var pendingSidecarResponsePages: [SKS3SidecarBundle] = []
            var sidecarUploadAssembler = SidecarUploadPageAssembler()

            func requireAuthenticatedPeerID(validating payloadPeerID: String? = nil) throws -> String {
                guard let boundPeerID = authenticatedPeerID else {
                    throw SyncErrorMessage(
                        code: .unauthorized,
                        message: "Peer identity must be cryptographically bound via TLS-PSK handshake before this request."
                    )
                }
                try SyncTLSConfiguration.validatePayloadPeerID(payloadPeerID, against: boundPeerID)
                return boundPeerID
            }

            while true {
                let frame = try await framed.receiveFrame()
                let streamID = frame.header.streamID

                do {
                    switch frame.header.msgType {
                    case .hello:
                        let msg = try frame.decodeJSON(SyncHelloMessage.self)
                        let peerID: String
                        if let boundPeerID = authenticatedPeerID {
                            try SyncTLSConfiguration.validatePayloadPeerID(msg.peerID, against: boundPeerID)
                            if let proof = msg.peerAuthProof,
                               let channelSecret = SyncTLSConfiguration.exportTLSChannelBindingSecret(from: nwConn) {
                                let creds = (try? pskStore.allCredentials()) ?? initialCredentials
                                guard SyncTLSConfiguration.verifyPeerBindingProof(
                                    proof,
                                    claimedPeerID: boundPeerID,
                                    channelSecret: channelSecret,
                                    credentials: creds
                                ) == boundPeerID else {
                                    throw SyncErrorMessage(
                                        code: .unauthorized,
                                        message: "TLS-bound peer authentication proof verification failed for '\(boundPeerID)'."
                                    )
                                }
                            }
                            peerID = boundPeerID
                        } else {
                            let claimed = msg.peerID.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !claimed.isEmpty,
                                  let proof = msg.peerAuthProof,
                                  let channelSecret = SyncTLSConfiguration.exportTLSChannelBindingSecret(from: nwConn) else {
                                throw SyncErrorMessage(
                                    code: .unauthorized,
                                    message: "Multi-peer TLS connection requires a valid TLS-bound peer authentication proof."
                                )
                            }
                            let creds = (try? pskStore.allCredentials()) ?? initialCredentials
                            guard let verifiedPeerID = SyncTLSConfiguration.verifyPeerBindingProof(
                                proof,
                                claimedPeerID: claimed,
                                channelSecret: channelSecret,
                                credentials: creds
                            ) else {
                                throw SyncErrorMessage(
                                    code: .unauthorized,
                                    message: "Invalid TLS-bound peer authentication proof for claimed peer '\(claimed)'."
                                )
                            }
                            authenticatedPeerID = verifiedPeerID
                            connectionPeerIDs[connID] = verifiedPeerID
                            peerID = verifiedPeerID
                        }
                        let resp = try await handler.handleHello(msg, fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .hello, streamID: streamID, body: resp))

                    case .scopeGet:
                        let msg = try frame.decodeJSON(SyncScopeGetMessage.self)
                        let peerID = try requireAuthenticatedPeerID(validating: msg.peerID)
                        let resp = try await handler.handleScopeGet(msg, fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .scopeGet, streamID: streamID, body: resp))

                    case .scopeUpdate:
                        let msg = try frame.decodeJSON(SyncScopeUpdateMessage.self)
                        let peerID = try requireAuthenticatedPeerID(validating: msg.peerID)
                        let resp = try await handler.handleScopeUpdate(msg, fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .scopeUpdate, streamID: streamID, body: resp))

                    case .changeLogReq:
                        let msg = try frame.decodeJSON(SyncChangeLogRequestMessage.self)
                        let peerID = try requireAuthenticatedPeerID()
                        let resp = try await handler.handleChangeLog(msg, fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .changeLogResp, streamID: streamID, body: resp))

                    case .mutationPush:
                        let msg = try frame.decodeJSON(SyncMutationPushMessage.self)
                        let peerID = try requireAuthenticatedPeerID(validating: msg.originDeviceID)
                        let ack = try await handler.handleMutationPush(msg, fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .mutationAck, streamID: streamID, body: ack))

                    case .fileChunkReq:
                        let msg = try frame.decodeJSON(SyncFileChunkRequestMessage.self)
                        // The name in the request is only taken for one of the paired devices, see there.
                        let peerID = authenticatedPeerID
                            ?? initialCredentials.first { $0.identity == msg.peerID }?.identity ?? "paired-peer"
                        let resp = try await handler.handleFileChunk(msg, fromPeerID: peerID)
                        try await framed.send(try resp.toFrame(streamID: streamID))

                    case .artworkReq:
                        let msg = try frame.decodeJSON(SyncArtworkRequestMessage.self)
                        let peerID = try requireAuthenticatedPeerID()
                        let resp = try await handler.handleArtwork(msg, fromPeerID: peerID)
                        try await framed.send(try resp.toFrame(streamID: streamID))

                    case .storageFull:
                        let msg = try frame.decodeJSON(SyncStorageFullMessage.self)
                        let peerID = authenticatedPeerID ?? "paired-peer"
                        await handler.handleStorageFull(msg, fromPeerID: peerID)

                    case .studioLinkControl:
                        let cmd = try frame.decodeJSON(StudioLinkControlCommand.self)
                        let peerID = try requireAuthenticatedPeerID()
                        let meters: StudioLinkMeterPayload
                        if var returned = try await handler.handleStudioLinkControl(cmd, fromPeerID: peerID) {
                            if returned.controlAck == nil {
                                returned.controlAck = StudioLinkControlAck(accepted: true)
                            }
                            meters = returned
                        } else {
                            meters = StudioLinkMeterPayload(
                                controlAck: StudioLinkControlAck(
                                    accepted: false,
                                    errorMessage: "Studio Link handler unavailable."
                                )
                            )
                        }
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkMeters, streamID: streamID, body: meters))

                    case .studioLinkMeters:
                        let peerID = try requireAuthenticatedPeerID()
                        let meters = try await handler.handleStudioLinkMetersRequest(fromPeerID: peerID)
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkMeters, streamID: streamID, body: meters))

                    case .studioLinkHandoff:
                        let payload = try frame.decodeJSON(StudioLinkHandoffPayload.self)
                        let peerID = try requireAuthenticatedPeerID()
                        var resp = try await handler.handleStudioLinkHandoff(payload, fromPeerID: peerID)
                        if resp.controlAck == nil {
                            resp.controlAck = StudioLinkControlAck(accepted: true)
                        }
                        try await framed.send(try SyncFrame.json(msgType: .studioLinkHandoff, streamID: streamID, body: resp))

                    case .sidecarSync:
                        let bundle = try frame.decodeJSON(SKS3SidecarBundle.self)
                        let peerID = try requireAuthenticatedPeerID(validating: bundle.originDeviceID)
                        let pageLimit = self.maxSidecarResponsePageBytes

                        if let reqPage = bundle.requestedResponsePageIndex {
                            sidecarUploadAssembler.reset()
                            if reqPage >= 0 && reqPage < pendingSidecarResponsePages.count {
                                let pageToSend = pendingSidecarResponsePages[reqPage]
                                if reqPage == pendingSidecarResponsePages.count - 1 {
                                    pendingSidecarResponsePages.removeAll()
                                }
                                try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: pageToSend))
                            } else {
                                let recomputed = try await handler.handleSidecarSync(
                                    SKS3SidecarBundle(originDeviceID: peerID),
                                    fromPeerID: peerID
                                )
                                let pages = SidecarMergeEngine.paginate(recomputed, maxEncodedBytes: pageLimit)
                                if reqPage >= 0 && reqPage < pages.count {
                                    if reqPage < pages.count - 1 {
                                        pendingSidecarResponsePages = pages
                                    } else {
                                        pendingSidecarResponsePages.removeAll()
                                    }
                                    try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: pages[reqPage]))
                                } else {
                                    pendingSidecarResponsePages.removeAll()
                                    let emptyFinal = SKS3SidecarBundle(
                                        originDeviceID: handler.serverPeerID,
                                        pageIndex: max(0, pages.count - 1),
                                        totalPages: max(1, pages.count)
                                    )
                                    try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: emptyFinal))
                                }
                            }
                        } else {
                            let step: SidecarUploadPageAssembler.StepResult
                            do {
                                step = try sidecarUploadAssembler.ingest(bundle, encodedByteCount: frame.payload.count)
                            } catch SidecarUploadPageAssembler.AssemblyError.invalidPagination(let reason),
                                    SidecarUploadPageAssembler.AssemblyError.limitExceeded(let reason) {
                                throw SyncErrorMessage(code: .protocolViolation, message: reason)
                            }
                            switch step {
                            case .bufferedWaitingForMore:
                                if bundle.pageIndex == 0 {
                                    pendingSidecarResponsePages.removeAll()
                                }
                                let ack = SKS3SidecarBundle(
                                    originDeviceID: handler.serverPeerID,
                                    pageIndex: 0,
                                    totalPages: 0
                                )
                                try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: ack))
                            case .complete(let assembledBundle):
                                let resp = try await handler.handleSidecarSync(assembledBundle, fromPeerID: peerID)
                                let pages = SidecarMergeEngine.paginate(resp, maxEncodedBytes: pageLimit)
                                if pages.count > 1 {
                                    pendingSidecarResponsePages = pages
                                } else {
                                    pendingSidecarResponsePages.removeAll()
                                }
                                try await framed.send(try SyncFrame.json(msgType: .sidecarSync, streamID: streamID, body: pages[0]))
                            }
                        }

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
    private var hasAuthenticatedHello: Bool = false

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
        let initFrame = try SyncFrame.json(msgType: .pairInit, body: handshake.makePairInitMessage())
        // The Mac may first ask its user to allow the keychain.
        let respFrame = try await withTaskCancellationHandler {
            try await framed.request(initFrame, timeoutSeconds: 120)
        } onCancel: {
            framed.close()
        }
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
        self.hasAuthenticatedHello = false
    }

    public func disconnect() async {
        controlConnection?.close()
        controlConnection = nil
        await dataPool?.close()
        dataPool = nil
        activePSK = nil
        hasAuthenticatedHello = false
    }

    /// Ensures the server connection has cryptographically bound `clientPeerID` via TLS-bound `hello` proof
    /// before issuing scoped requests on multi-peer servers (no-op if `hello(...)` already succeeded).
    private func ensureSessionPeerBoundIfNeeded() async throws {
        guard !hasAuthenticatedHello else { return }
        _ = try await hello(
            SyncHelloMessage(
                peerID: clientPeerID,
                displayName: "",
                deviceModel: ""
            )
        )
    }

    public func hello(_ local: SyncHelloMessage) async throws -> SyncHelloMessage {
        let conn = try requireControlConnection()
        var outgoing = local
        if outgoing.peerAuthProof == nil,
           let psk = activePSK,
           let channelSecret = SyncTLSConfiguration.exportTLSChannelBindingSecret(from: conn.connection) {
            let effectivePeerID = outgoing.peerID.isEmpty ? clientPeerID : outgoing.peerID
            let proof = SyncTLSConfiguration.computePeerBindingProof(
                psk: psk,
                peerID: effectivePeerID,
                channelSecret: channelSecret
            )
            outgoing = SyncHelloMessage(
                peerID: effectivePeerID,
                displayName: outgoing.displayName,
                deviceModel: outgoing.deviceModel,
                protocolVersion: outgoing.protocolVersion,
                capabilities: outgoing.capabilities,
                latestChangeSeq: outgoing.latestChangeSeq,
                availableStorageBytes: outgoing.availableStorageBytes,
                peerAuthProof: proof
            )
        }
        let resp = try await conn.request(try SyncFrame.json(msgType: .hello, body: outgoing), timeoutSeconds: 120)
        guard resp.header.msgType == .hello else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        let decoded = try resp.decodeJSON(SyncHelloMessage.self)
        hasAuthenticatedHello = true
        return decoded
    }

    public func getScope() async throws -> SyncScopeResponseMessage {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let req = SyncScopeGetMessage(peerID: clientPeerID)
        let resp = try await conn.request(try SyncFrame.json(msgType: .scopeGet, body: req))
        guard resp.header.msgType == .scopeGet else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncScopeResponseMessage.self)
    }

    public func updateScope(_ scope: SyncScopeConfiguration) async throws -> SyncScopeResponseMessage {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let req = SyncScopeUpdateMessage(peerID: clientPeerID, scope: scope)
        let resp = try await conn.request(try SyncFrame.json(msgType: .scopeUpdate, body: req))
        guard resp.header.msgType == .scopeUpdate else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncScopeResponseMessage.self)
    }

    /// Fetches changes after `afterSeq`. The first sync (`afterSeq == 0`) and `fullSnapshot` also return everything
    /// in scope; a large library arrives in several pages, which are joined into one response here.
    public func fetchChangeLog(
        afterSeq: Int64,
        limit: Int = 2000,
        fullSnapshot: Bool = false
    ) async throws -> SyncChangeLogResponseMessage {
        let first = try await requestChangeLog(SyncChangeLogRequestMessage(
            afterSeq: afterSeq,
            limit: limit,
            snapshotCursor: (fullSnapshot || afterSeq == 0) ? "" : nil,
            acceptsPlaylistParts: true
        ))
        var nextCursor = first.nextSnapshotCursor
        var tracks = first.tracks
        var playlistSnapshots = first.playlistSnapshots
        while let cursor = nextCursor {
            try Task.checkCancellation()
            let page = try await requestChangeLog(SyncChangeLogRequestMessage(
                afterSeq: afterSeq,
                limit: limit,
                snapshotCursor: cursor,
                acceptsPlaylistParts: true
            ))
            tracks.append(contentsOf: page.tracks)
            playlistSnapshots.append(contentsOf: page.playlistSnapshots)
            guard let next = page.nextSnapshotCursor, next > cursor else { break }
            nextCursor = next
        }
        let wholeSnapshots = SyncPlaylistSnapshot.joined(playlistSnapshots)
        let snapshotsByID = Dictionary(wholeSnapshots.map { ($0.playlistID, $0) }, uniquingKeysWith: { first, _ in first })
        // The Mac leaves out the songs of a long playlist, because they are in its entries already.
        let manualPlaylists = first.manualPlaylists.map { playlist -> ManualPlaylist in
            guard playlist.trackIDs.isEmpty, let snapshot = snapshotsByID[playlist.id] else { return playlist }
            var whole = playlist
            whole.trackIDs = snapshot.liveTrackIDs
            return whole
        }
        // Keep the first page's position in the change log, so edits made on the Mac while the pages were
        // arriving are picked up by the next request.
        return SyncChangeLogResponseMessage(
            entries: first.entries,
            latestSeq: first.latestSeq,
            hasMore: first.hasMore,
            tracks: tracks,
            manualPlaylists: manualPlaylists,
            smartPlaylists: first.smartPlaylists,
            studioCustomisation: first.studioCustomisation,
            playlistSnapshots: wholeSnapshots,
            leftOutByLimit: first.leftOutByLimit
        )
    }

    private func requestChangeLog(_ req: SyncChangeLogRequestMessage) async throws -> SyncChangeLogResponseMessage {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let resp = try await conn.request(
            try SyncFrame.json(msgType: .changeLogReq, body: req),
            timeoutSeconds: SyncFramedConnection.longReplyTimeoutSeconds
        )
        guard resp.header.msgType == .changeLogResp else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncChangeLogResponseMessage.self)
    }

    public func pushMutations(_ push: SyncMutationPushMessage) async throws -> SyncMutationAckMessage {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        // Tag edits can rewrite many files. Giving up early would send plays again that the Mac is still counting.
        let resp = try await conn.request(
            try SyncFrame.json(msgType: .mutationPush, body: push),
            timeoutSeconds: SyncFramedConnection.longReplyTimeoutSeconds
        )
        guard resp.header.msgType == .mutationAck else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SyncMutationAckMessage.self)
    }

    public func fetchArtwork(sha256: String) async throws -> SyncArtworkResponseMessage {
        try await ensureSessionPeerBoundIfNeeded()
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
    /// Keeps backward compatibility with legacy servers returning empty payloads or genuine meter/handoff payloads
    /// without an explicit `controlAck`, while strictly rejecting arbitrary unrelated JSON objects.
    public static func decodeStudioLinkControlAck(from frame: SyncFrame) throws -> StudioLinkControlAck {
        if frame.payload.isEmpty {
            return StudioLinkControlAck(accepted: true)
        }
        guard let rawObject = try? JSONSerialization.jsonObject(with: frame.payload),
              let dict = rawObject as? [String: Any] else {
            return StudioLinkControlAck(accepted: false, errorMessage: "Invalid Studio Link response.")
        }
        if dict["accepted"] is Bool,
           let directAck = try? frame.decodeJSON(StudioLinkControlAck.self) {
            return directAck
        }
        if dict["queueTrackIDs"] != nil,
           let handoff = try? frame.decodeJSON(StudioLinkHandoffPayload.self) {
            return handoff.controlAck ?? StudioLinkControlAck(accepted: true)
        }
        let hasMeterKeys = dict["updatedAt"] != nil
            || dict["isPlaying"] != nil
            || dict["outputDeviceName"] != nil
            || dict["controlAck"] != nil
        if hasMeterKeys,
           let meters = try? frame.decodeJSON(StudioLinkMeterPayload.self) {
            return meters.controlAck ?? StudioLinkControlAck(accepted: true)
        }
        return StudioLinkControlAck(accepted: false, errorMessage: "Invalid Studio Link response.")
    }

    public func sendStudioLinkControl(_ command: StudioLinkControlCommand) async throws -> StudioLinkMeterPayload {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .studioLinkControl, body: command), timeoutSeconds: 15)
        guard resp.header.msgType == .studioLinkMeters || resp.header.msgType == .studioLinkControl else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        if resp.payload.isEmpty {
            return StudioLinkMeterPayload(controlAck: StudioLinkControlAck(accepted: true))
        }
        let ack = try Self.decodeStudioLinkControlAck(from: resp)
        if let rawObject = try? JSONSerialization.jsonObject(with: resp.payload),
           let dict = rawObject as? [String: Any],
           dict["updatedAt"] != nil || dict["isPlaying"] != nil || dict["outputDeviceName"] != nil,
           var meters = try? resp.decodeJSON(StudioLinkMeterPayload.self) {
            if meters.controlAck == nil {
                meters.controlAck = ack
            }
            return meters
        }
        return StudioLinkMeterPayload(controlAck: ack)
    }

    /// Sends a StudioLink control command and returns its explicit `StudioLinkControlAck` (defaulting to accepted on legacy servers).
    public func sendStudioLinkControlAck(_ command: StudioLinkControlCommand) async throws -> StudioLinkControlAck {
        let meters = try await sendStudioLinkControl(command)
        return meters.controlAck ?? StudioLinkControlAck(accepted: false, errorMessage: "Invalid Studio Link response.")
    }

    public func requestStudioLinkMeters() async throws -> StudioLinkMeterPayload {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame(msgType: .studioLinkMeters, payload: Data()), timeoutSeconds: 15)
        guard resp.header.msgType == .studioLinkMeters else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(StudioLinkMeterPayload.self)
    }

    public func sendStudioLinkHandoff(_ payload: StudioLinkHandoffPayload) async throws -> StudioLinkHandoffPayload {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .studioLinkHandoff, body: payload), timeoutSeconds: 30)
        guard resp.header.msgType == .studioLinkHandoff else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        if resp.payload.isEmpty {
            return StudioLinkHandoffPayload(controlAck: StudioLinkControlAck(accepted: true))
        }
        let ack = try Self.decodeStudioLinkControlAck(from: resp)
        if let rawObject = try? JSONSerialization.jsonObject(with: resp.payload),
           let dict = rawObject as? [String: Any],
           dict["queueTrackIDs"] != nil,
           var handoff = try? resp.decodeJSON(StudioLinkHandoffPayload.self) {
            if handoff.controlAck == nil {
                handoff.controlAck = ack
            }
            return handoff
        }
        return StudioLinkHandoffPayload(controlAck: ack)
    }

    /// Sends a StudioLink handoff payload and returns its explicit `StudioLinkControlAck` (defaulting to accepted on legacy servers).
    public func sendStudioLinkHandoffAck(_ payload: StudioLinkHandoffPayload) async throws -> StudioLinkControlAck {
        let handoff = try await sendStudioLinkHandoff(payload)
        return handoff.controlAck ?? StudioLinkControlAck(accepted: false, errorMessage: "Invalid Studio Link response.")
    }

    public func syncSidecarBundle(_ bundle: SKS3SidecarBundle) async throws -> SKS3SidecarBundle {
        try await ensureSessionPeerBoundIfNeeded()
        let conn = try requireControlConnection()
        let resp = try await conn.request(try SyncFrame.json(msgType: .sidecarSync, body: bundle))
        guard resp.header.msgType == .sidecarSync else {
            throw SyncTransferError.unexpectedResponse(resp.header.msgType)
        }
        return try resp.decodeJSON(SKS3SidecarBundle.self)
    }

    /// Paginates `localBundle` below `maxEncodedBytes`, uploads all pages sequentially via `.sidecarSync`,
    /// and pulls + merges every paginated response page via `requestedResponsePageIndex`.
    public func syncSidecarBundlePaginated(
        _ localBundle: SKS3SidecarBundle,
        maxEncodedBytes: Int = 4 * 1024 * 1024
    ) async throws -> SKS3SidecarBundle {
        var outbound = localBundle
        if outbound.originDeviceID.isEmpty {
            outbound.originDeviceID = clientPeerID
        }
        outbound.requestedResponsePageIndex = nil

        let uploadPages = SidecarMergeEngine.paginate(outbound, maxEncodedBytes: maxEncodedBytes)
        var firstResp = SKS3SidecarBundle(originDeviceID: serverPeerID)
        for (idx, page) in uploadPages.enumerated() {
            let resp = try await syncSidecarBundle(page)
            if idx == uploadPages.count - 1 {
                firstResp = resp
            }
        }

        var accumulated = firstResp
        if firstResp.totalPages > 1 {
            for nextIdx in 1..<firstResp.totalPages {
                let pageReq = SKS3SidecarBundle(
                    originDeviceID: clientPeerID,
                    pageIndex: 0,
                    totalPages: 1,
                    requestedResponsePageIndex: nextIdx
                )
                let nextResp = try await syncSidecarBundle(pageReq)
                accumulated = SidecarMergeEngine.merge(local: accumulated, incoming: nextResp)
            }
        }
        accumulated.pageIndex = 0
        accumulated.totalPages = 1
        accumulated.requestedResponsePageIndex = nil
        accumulated.mark = firstResp.mark
        return accumulated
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
        // Stopped while the connections were being opened: nothing else would end the wait for the first answer.
        try Task.checkCancellation()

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
