#if os(macOS)
import Darwin
import Foundation
import Network
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync

// MARK: - Server Models & Telemetry

/// Metadata describing an active single-use 6-digit pairing window on Mac.
public struct MacPairingSessionInfo: Sendable, Hashable {
    public let sessionID: UUID
    public let code: String
    public let createdAt: Date
    public let expiresAt: Date
    public let pairingPort: UInt16
    public let syncPort: UInt16

    public init(
        sessionID: UUID,
        code: String,
        createdAt: Date,
        expiresAt: Date,
        pairingPort: UInt16,
        syncPort: UInt16
    ) {
        self.sessionID = sessionID
        self.code = code
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.pairingPort = pairingPort
        self.syncPort = syncPort
    }
}

/// Live connection and transfer telemetry published by `MacCompanionSyncServer` for the Mac UI.
public struct MacSyncTelemetry: Sendable, Hashable {
    public var activePeerID: String?
    public var activePeerName: String?
    public var isSyncing: Bool
    public var bytesPerSecond: Double
    public var currentTrackTitle: String?
    public var completedTracks: Int
    public var totalTracks: Int
    public var connectedPeerIDs: Set<String>
    public var storageFullNotice: SyncStorageFullMessage?
    public var storageFullPeerID: String?
    public var lastActivityAt: Date?

    public init(
        activePeerID: String? = nil,
        activePeerName: String? = nil,
        isSyncing: Bool = false,
        bytesPerSecond: Double = 0,
        currentTrackTitle: String? = nil,
        completedTracks: Int = 0,
        totalTracks: Int = 0,
        connectedPeerIDs: Set<String> = [],
        storageFullNotice: SyncStorageFullMessage? = nil,
        storageFullPeerID: String? = nil,
        lastActivityAt: Date? = nil
    ) {
        self.activePeerID = activePeerID
        self.activePeerName = activePeerName
        self.isSyncing = isSyncing
        self.bytesPerSecond = bytesPerSecond
        self.currentTrackTitle = currentTrackTitle
        self.completedTracks = completedTracks
        self.totalTracks = totalTracks
        self.connectedPeerIDs = connectedPeerIDs
        self.storageFullNotice = storageFullNotice
        self.storageFullPeerID = storageFullPeerID
        self.lastActivityAt = lastActivityAt
    }
}

/// Merged incoming mobile tag edit handed off to Mac `AppState` so Mac enforces its own `TagWritePolicy`.
public struct MacSyncedTagEditItem: Sendable, Hashable {
    public let originalTrack: Track
    public let outcome: TagEditMergeOutcome
    public let writePolicy: TagWritePolicy

    public init(originalTrack: Track, outcome: TagEditMergeOutcome, writePolicy: TagWritePolicy) {
        self.originalTrack = originalTrack
        self.outcome = outcome
        self.writePolicy = writePolicy
    }
}

/// Summary of mutations applied from an incoming iPhone/iPad `mutationPush` batch.
public struct MacSyncMutationSummary: Sendable, Hashable {
    public let peerID: String
    public let batchID: UUID
    public let playsAdded: Int
    public let skipsAdded: Int
    public let ratingsUpdated: Int
    public let lovedUpdated: Int
    public let playlistsMerged: Int
    public let tagEditsApplied: Int
    public let wroteAudioFilesToDisk: Bool
    /// Set when the edited tags could not be written to the audio files and were saved in the library only.
    public let tagWriteError: String?
    public let studioCustomisationUpdated: Bool

    public init(
        peerID: String,
        batchID: UUID,
        playsAdded: Int = 0,
        skipsAdded: Int = 0,
        ratingsUpdated: Int = 0,
        lovedUpdated: Int = 0,
        playlistsMerged: Int = 0,
        tagEditsApplied: Int = 0,
        wroteAudioFilesToDisk: Bool = false,
        tagWriteError: String? = nil,
        studioCustomisationUpdated: Bool = false
    ) {
        self.peerID = peerID
        self.batchID = batchID
        self.playsAdded = playsAdded
        self.skipsAdded = skipsAdded
        self.ratingsUpdated = ratingsUpdated
        self.lovedUpdated = lovedUpdated
        self.playlistsMerged = playlistsMerged
        self.tagEditsApplied = tagEditsApplied
        self.wroteAudioFilesToDisk = wroteAudioFilesToDisk
        self.tagWriteError = tagWriteError
        self.studioCustomisationUpdated = studioCustomisationUpdated
    }
}

/// Evaluated scope resolution summary for a paired device.
public struct MacResolvedSyncScope: Sendable {
    public let tracks: [Track]
    public let manualPlaylists: [ManualPlaylist]
    public let smartPlaylists: [SmartPlaylist]
    public let estimatedTransferBytes: Int64
    public let skippedUnsupportedCount: Int
    public let skippedUnsupportedSummary: String?
    /// The space limit keeps chosen songs away.
    public let limitLeftSongsOut: Bool

    public init(
        tracks: [Track],
        manualPlaylists: [ManualPlaylist],
        smartPlaylists: [SmartPlaylist],
        estimatedTransferBytes: Int64,
        skippedUnsupportedCount: Int,
        skippedUnsupportedSummary: String?,
        limitLeftSongsOut: Bool = false
    ) {
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.smartPlaylists = smartPlaylists
        self.estimatedTransferBytes = estimatedTransferBytes
        self.skippedUnsupportedCount = skippedUnsupportedCount
        self.skippedUnsupportedSummary = skippedUnsupportedSummary
        self.limitLeftSongsOut = limitLeftSongsOut
    }
}

// MARK: - Weak Handler Bridge (Prevents Actor <-> Listener Retain Cycle)

private final class MacServerHandlerBridge: SyncServerHandler, @unchecked Sendable {
    let serverPeerID: String
    let serverDisplayName: String
    let serverDeviceModel: String
    private weak var server: MacCompanionSyncServer?

    init(
        server: MacCompanionSyncServer,
        serverPeerID: String,
        serverDisplayName: String,
        serverDeviceModel: String
    ) {
        self.server = server
        self.serverPeerID = serverPeerID
        self.serverDisplayName = serverDisplayName
        self.serverDeviceModel = serverDeviceModel
    }

    private func requireServer() throws -> MacCompanionSyncServer {
        guard let server else {
            throw SyncErrorMessage(code: .internalError, message: String(localized: "Mac sync server is no longer running."))
        }
        return server
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        try await requireServer().handleHello(hello, fromPeerID: fromPeerID)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        try await requireServer().handleScopeGet(req, fromPeerID: fromPeerID)
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        try await requireServer().handleScopeUpdate(req, fromPeerID: fromPeerID)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        try await requireServer().handleChangeLog(req, fromPeerID: fromPeerID)
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        try await requireServer().handleMutationPush(req, fromPeerID: fromPeerID)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        try await requireServer().handleFileChunk(req, fromPeerID: fromPeerID)
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        try await requireServer().handleArtwork(req, fromPeerID: fromPeerID)
    }

    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {
        guard let server else { return }
        await server.handleStorageFull(notice, fromPeerID: fromPeerID)
    }

    func didPairPeer(_ result: SyncPairingResult) async {
        guard let server else { return }
        await server.didPairPeer(result)
    }

    func handleStudioLinkControl(_ command: StudioLinkControlCommand, fromPeerID: String) async throws -> StudioLinkMeterPayload? {
        try await requireServer().handleStudioLinkControl(command, fromPeerID: fromPeerID)
    }

    func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload {
        try await requireServer().handleStudioLinkMetersRequest(fromPeerID: fromPeerID)
    }

    func handleStudioLinkHandoff(_ payload: StudioLinkHandoffPayload, fromPeerID: String) async throws -> StudioLinkHandoffPayload {
        try await requireServer().handleStudioLinkHandoff(payload, fromPeerID: fromPeerID)
    }

    func handleSidecarSync(_ bundle: SKS3SidecarBundle, fromPeerID: String) async throws -> SKS3SidecarBundle {
        try await requireServer().handleSidecarSync(bundle, fromPeerID: fromPeerID)
    }
}

// MARK: - One After the Other

/// Lets one piece of work through at a time, in the order of arrival. An actor alone does not: it takes the next request
/// at every `await`.
private final class SyncTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func begin() async {
        await withCheckedContinuation { continuation in
            let isFree = lock.withLock { () -> Bool in
                if isBusy {
                    waiting.append(continuation)
                    return false
                }
                isBusy = true
                return true
            }
            if isFree { continuation.resume() }
        }
    }

    func end() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if waiting.isEmpty {
                isBusy = false
                return nil
            }
            return waiting.removeFirst()
        }
        next?.resume()
    }
}

// MARK: - MacCompanionSyncServer

/// macOS Wi-Fi Sync server wrapping `SyncServerListener` (`_sonokeep-sync._tcp`, `includePeerToPeer = true`,
/// TLS 1.2 PSK) and bridging SQLite `LibraryDatabase`, `SyncMergeEngine`, and `MacSyncTranscodeCache`.
public actor MacCompanionSyncServer: SyncServerHandler {
    public nonisolated let serverPeerID: String
    public nonisolated let serverDisplayName: String
    public nonisolated let serverDeviceModel: String

    public let database: LibraryDatabase
    public let pskStore: any SyncPSKStore
    public let transcodeCache: MacSyncTranscodeCache
    public let stateDirectory: URL
    private let smartPlaylistEvaluator: SmartPlaylistEvaluator
    private let defaultScopeForNewPeers: SyncScopeConfiguration

    private let tagWritePolicyProvider: @Sendable () async -> TagWritePolicy
    private let onTagEditsMerged: (@Sendable ([MacSyncedTagEditItem]) async throws -> Void)?
    private let onLibraryDidMutate: (@Sendable (MacSyncMutationSummary) async -> Void)?
    private let onTelemetryChanged: (@Sendable (MacSyncTelemetry) async -> Void)?
    private let onPeerPaired: (@Sendable (SyncPeerRecord) async -> Void)?
    private let studioCustomisationProvider: (@Sendable () async -> SyncedStudioCustomisation?)?
    private let onStudioCustomisationReceived: (@Sendable (SyncedStudioCustomisation) async -> Bool)?
    private let onStudioLinkControl: (@Sendable (StudioLinkControlCommand, String) async throws -> StudioLinkMeterPayload?)?
    private let studioLinkMetersProvider: (@Sendable (String) async throws -> StudioLinkMeterPayload)?
    private let onStudioLinkHandoff: (@Sendable (StudioLinkHandoffPayload, String) async throws -> StudioLinkHandoffPayload)?
    private let onSidecarSync: (@Sendable (SKS3SidecarBundle, String, Set<UUID>?, Set<String>?, Bool) async throws -> SKS3SidecarBundle)?

    /// The album notes, which are not in the database. Without them and with `onSidecarSync` everything is always exchanged.
    private let albumNotesProvider: (@Sendable () async -> [AlbumNoteRecord])?
    private let onUnexpectedStop: (@Sendable (Error) async -> Void)?

    private var listener: SyncServerListener?
    private var advertiseBonjourEnabled: Bool = true
    public private(set) var isRunning: Bool = false
    public private(set) var syncPort: UInt16?
    public private(set) var pairingPort: UInt16?
    public private(set) var telemetry: MacSyncTelemetry = MacSyncTelemetry()
    /// Count of in-flight sync RPCs (scope updates, change-log snapshots, mutation pushes, file chunks, artwork)
    /// so `telemetry.isSyncing` covers the COMPLETE sync lifecycle (H6).
    private var activeSyncRPCs: Int = 0
    /// True while `stop()` is rejecting new RPCs and awaiting in-flight RPC drain before SQLite closes (H6b).
    private var isShuttingDown: Bool = false
    private var shutdownDrainContinuations: [CheckedContinuation<Void, Never>] = []
    /// Optional deterministic test hook invoked mid-flight inside `handleMutationPush` to verify shutdown drain.
    private var onBeforeMutationPushCommitForTesting: (@Sendable () async -> Void)? = nil

    public func setBeforeMutationPushCommitHookForTesting(_ hook: (@Sendable () async -> Void)?) {
        self.onBeforeMutationPushCommitForTesting = hook
    }

    /// Target size of one change-log response, well below the 8 MiB frame limit.
    private var maxChangeLogPageBytes: Int = 5_500_000

    internal func setMaxChangeLogPageBytesForTesting(_ bytes: Int) {
        maxChangeLogPageBytes = bytes
    }

    // In-memory indexes & transfer rate tracking
    private var sha256ToTrackID: [String: UUID] = [:]
    private var fallbackAppliedBatchIDs: [String: Set<UUID>] = [:]
    private var playlistSnapshotsByID: [UUID: SyncPlaylistSnapshot] = [:]
    /// Changes from phones are applied one push after the other. A push sent again waits for the first and is then known.
    private let pushTurn = SyncTurn()
    /// Held while a stored playlist and its snapshot are read or changed together. When one is older than the other,
    /// what a phone has just added looks like an edit on this Mac.
    private let playlistTurn = SyncTurn()
    /// Devices whose running sync was cancelled on this Mac. Their next sync is welcome.
    private var stoppedPeers: Set<String> = []
    private var completedTrackHashesInBurst: Set<String> = []
    private var throughputSamples: [(timestamp: TimeInterval, bytes: Int64)] = []
    private var idleResetTask: Task<Void, Never>?
    /// The Mac is not to fall asleep while it sends music, see `stayAwake`.
    private var awakeActivity: (any NSObjectProtocol)?
    private var lastWorkForSync = Date.distantPast
    internal var isKeepingMacAwake: Bool { awakeActivity != nil }
    private var wholeLibraryResponse: (latest: Int64, stats: LibraryStats, response: SyncScopeResponseMessage)?

    public init(
        database: LibraryDatabase,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        transcodeCache: MacSyncTranscodeCache? = nil,
        stateDirectory: URL? = nil,
        serverPeerID: String? = nil,
        serverDisplayName: String? = nil,
        serverDeviceModel: String? = nil,
        smartPlaylistEvaluator: SmartPlaylistEvaluator = SmartPlaylistEvaluator(),
        defaultScopeForNewPeers: SyncScopeConfiguration = SyncScopeConfiguration(),
        tagWritePolicyProvider: @escaping @Sendable () async -> TagWritePolicy = { .neverModifyFiles },
        onTagEditsMerged: (@Sendable ([MacSyncedTagEditItem]) async throws -> Void)? = nil,
        onLibraryDidMutate: (@Sendable (MacSyncMutationSummary) async -> Void)? = nil,
        onTelemetryChanged: (@Sendable (MacSyncTelemetry) async -> Void)? = nil,
        onPeerPaired: (@Sendable (SyncPeerRecord) async -> Void)? = nil,
        studioCustomisationProvider: (@Sendable () async -> SyncedStudioCustomisation?)? = nil,
        onStudioCustomisationReceived: (@Sendable (SyncedStudioCustomisation) async -> Bool)? = nil,
        onStudioLinkControl: (@Sendable (StudioLinkControlCommand, String) async throws -> StudioLinkMeterPayload?)? = nil,
        studioLinkMetersProvider: (@Sendable (String) async throws -> StudioLinkMeterPayload)? = nil,
        onStudioLinkHandoff: (@Sendable (StudioLinkHandoffPayload, String) async throws -> StudioLinkHandoffPayload)? = nil,
        onSidecarSync: (@Sendable (SKS3SidecarBundle, String, Set<UUID>?, Set<String>?, Bool) async throws -> SKS3SidecarBundle)? = nil,
        albumNotesProvider: (@Sendable () async -> [AlbumNoteRecord])? = nil,
        onUnexpectedStop: (@Sendable (Error) async -> Void)? = nil
    ) {
        self.albumNotesProvider = albumNotesProvider
        let resolvedStateDir: URL
        if let stateDirectory {
            resolvedStateDir = stateDirectory.standardizedFileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedStateDir = appSupport
                .appendingPathComponent("SonoKeep", isDirectory: true)
                .appendingPathComponent("SyncState", isDirectory: true)
                .standardizedFileURL
        }
        self.stateDirectory = resolvedStateDir
        self.database = database
        self.pskStore = pskStore
        self.transcodeCache = transcodeCache ?? MacSyncTranscodeCache()
        self.smartPlaylistEvaluator = smartPlaylistEvaluator
        self.defaultScopeForNewPeers = defaultScopeForNewPeers
        self.tagWritePolicyProvider = tagWritePolicyProvider
        self.onTagEditsMerged = onTagEditsMerged
        self.onLibraryDidMutate = onLibraryDidMutate
        self.onTelemetryChanged = onTelemetryChanged
        self.onPeerPaired = onPeerPaired
        self.studioCustomisationProvider = studioCustomisationProvider
        self.onStudioCustomisationReceived = onStudioCustomisationReceived
        self.onStudioLinkControl = onStudioLinkControl
        self.studioLinkMetersProvider = studioLinkMetersProvider
        self.onStudioLinkHandoff = onStudioLinkHandoff
        self.onSidecarSync = onSidecarSync
        self.onUnexpectedStop = onUnexpectedStop

        if let serverPeerID, !serverPeerID.isEmpty {
            self.serverPeerID = serverPeerID
        } else {
            self.serverPeerID = Self.loadOrCreateServerPeerID(in: resolvedStateDir)
        }
        let hostName = serverDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverDisplayName = (hostName?.isEmpty == false)
            ? hostName!
            : (Host.current().localizedName ?? "SonoKeep Mac")
        self.serverDeviceModel = serverDeviceModel ?? Self.currentHardwareModel()
        self.playlistSnapshotsByID = Self.loadPlaylistSnapshots(in: resolvedStateDir)
    }

    // MARK: - Lifecycle & Pairing Controls

    /// Starts (or reloads) the authenticated TLS 1.2 PSK sync server advertising `_sonokeep-sync._tcp`.
    /// - Parameter asksPeer: "Sync Now" was pressed beside this device. When it is nearby, it answers at once.
    @discardableResult
    public func start(advertiseBonjour: Bool = true, asksPeer: String? = nil) async throws -> UInt16 {
        self.isShuttingDown = false
        self.advertiseBonjourEnabled = advertiseBonjour
        let activeListener = ensureListener()
        let port = try await activeListener.startSyncListener(advertiseBonjour: advertiseBonjour, asksPeer: asksPeer)
        self.syncPort = port
        self.isRunning = true
        return port
    }

    /// macOS ended the listener. A running transfer keeps its connection.
    private func listenerDidStop(_ error: Error) async {
        guard isRunning, !isShuttingDown else { return }
        isRunning = false
        syncPort = nil
        await onUnexpectedStop?(error)
    }

    /// Does what happens when macOS ends the running listener.
    internal func endListenerForTesting(_ error: Error) async {
        await listener?.endSyncListenerForTesting(error)
    }

    /// Stops both the authenticated sync listener and any active pairing window.
    public func stop() async {
        // H6b: Reject all new RPCs immediately, stop accepting connections, and DRAIN every in-flight RPC
        // BEFORE clearing state or allowing the caller to close `LibraryDatabase`!
        isShuttingDown = true
        idleResetTask?.cancel()
        idleResetTask = nil
        endStayingAwake()
        if let activeListener = listener {
            await activeListener.stopAll()
        }
        listener = nil
        if activeSyncRPCs > 0 {
            await withCheckedContinuation { continuation in
                if activeSyncRPCs == 0 {
                    continuation.resume()
                } else {
                    shutdownDrainContinuations.append(continuation)
                }
            }
        }
        isRunning = false
        syncPort = nil
        pairingPort = nil
        completedTrackHashesInBurst.removeAll()
        throughputSamples.removeAll()
        telemetry = MacSyncTelemetry()
        await emitTelemetry()
        // Keep `isShuttingDown == true` while stopped so any stray post-teardown RPC is rejected until `start()`.
    }

    /// Opens a single-use 6-digit pairing session (default 180 seconds, max 5 failed attempts).
    public func startPairingSession(
        code: String? = nil,
        ttlSeconds: TimeInterval = SyncPairingManager.defaultTTLSeconds
    ) async throws -> MacPairingSessionInfo {
        self.isShuttingDown = false
        let activeListener = ensureListener()
        if !isRunning {
            let port = try await activeListener.startSyncListener(advertiseBonjour: advertiseBonjourEnabled)
            self.syncPort = port
            self.isRunning = true
        }
        let (snapshot, pPort) = try await activeListener.startPairingWindow(code: code, ttlSeconds: ttlSeconds)
        self.pairingPort = pPort
        let sPort = await activeListener.syncPort ?? self.syncPort ?? 0
        self.syncPort = sPort
        return MacPairingSessionInfo(
            sessionID: snapshot.sessionID,
            code: snapshot.code,
            createdAt: snapshot.createdAt,
            expiresAt: snapshot.expiresAt,
            pairingPort: pPort,
            syncPort: sPort
        )
    }

    /// `false` once the pairing window has closed, including after too many wrong codes.
    public func isPairingWindowOpen() async -> Bool {
        await listener?.isPairingWindowOpen ?? false
    }

    /// Cancels any currently open 6-digit pairing window.
    public func cancelPairingSession() async {
        await listener?.stopPairingWindow()
        self.pairingPort = nil
    }

    /// Returns the underlying `SyncPairingManager` (useful for inspecting session state or testing).
    public func pairingManager() async -> SyncPairingManager {
        await ensureListener().pairingManager
    }

    /// Lists all paired iPhone/iPad peers persisted in SQLite.
    public func listPairedPeers() async throws -> [SyncPeerRecord] {
        try await database.fetchSyncPeers()
    }

    /// Removes a paired device from both Keychain (`SyncPSKStore`) and SQLite, reloading the TLS-PSK listener.
    public func unpairPeer(peerID: String) async throws {
        try pskStore.deletePSK(forPeerID: peerID)
        // A phone that is paired again may still have a batch it got no answer for. Its plays must not count twice.
        let applied = try await database.fetchSyncPeer(peerID: peerID)?.appliedBatchIDs ?? []
        try await database.deleteSyncPeer(peerID: peerID)
        fallbackAppliedBatchIDs[peerID, default: []].formUnion(applied)
        telemetry.connectedPeerIDs.remove(peerID)
        if telemetry.activePeerID == peerID {
            telemetry.activePeerID = nil
            telemetry.activePeerName = nil
            // H6b: Centralize idle-state transitions — NEVER clear `isSyncing` while another RPC is in flight!
            if activeSyncRPCs == 0 {
                telemetry.isSyncing = false
                telemetry.bytesPerSecond = 0
                telemetry.currentTrackTitle = nil
            }
        }
        if isRunning, let activeListener = listener {
            let port = try await activeListener.revokePeer(peerID, advertiseBonjour: advertiseBonjourEnabled)
            self.syncPort = port
        } else {
            await listener?.closeConnections(ofPeer: peerID)
        }
        await emitTelemetry()
    }

    /// Ends the running sync of a device. It hears that with its next request and then does not start again by itself.
    public func cancelSync(ofPeer peerID: String) {
        stoppedPeers.insert(peerID)
    }

    /// The first sync of a large library takes hours, and nobody touches the Mac meanwhile. Called for songs and lists, not
    /// for the remote control: an open page on the phone is no reason to stay awake. Ends five minutes after the last one.
    private func stayAwake() {
        lastWorkForSync = Date()
        guard awakeActivity == nil, !isShuttingDown else { return }
        awakeActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .idleSystemSleepDisabled],
            reason: String(localized: "Device sync in progress")
        )
        Task { [weak self] in
            repeat { try? await Task.sleep(nanoseconds: 30_000_000_000) } while await self?.isStillAtWork() == true
        }
    }

    private func isStillAtWork() -> Bool {
        guard awakeActivity != nil else { return false }
        if abs(lastWorkForSync.timeIntervalSinceNow) < 300 { return true }
        endStayingAwake()
        return false
    }

    private func endStayingAwake() {
        guard let activity = awakeActivity else { return }
        awakeActivity = nil
        ProcessInfo.processInfo.endActivity(activity)
    }

    private func refuseIfStopped(_ peerID: String) throws {
        guard stoppedPeers.contains(peerID) else { return }
        throw SyncErrorMessage(code: .stopped, message: String(localized: "Sync cancelled"))
    }

    /// Updates a paired peer's sync scope from the Mac UI and returns its recalculated size summary.
    public func updatePeerScope(
        peerID: String,
        scope: SyncScopeConfiguration
    ) async throws -> SyncScopeResponseMessage {
        try await database.updateSyncPeer(
            peerID: peerID, orInsert: SyncPeerRecord(peerID: peerID, displayName: peerID, scope: scope)
        ) { $0.scope = scope }
        return try await computeScopeResponse(for: scope)
    }

    /// Evaluates scope membership, transfer byte estimate, and skipped DSD/WMA counts for `scope`.
    public func computeScopeResponse(for scope: SyncScopeConfiguration) async throws -> SyncScopeResponseMessage {
        // Every sync asks. For the whole library the answer only has its size, which needs no second reading of all songs
        // when nothing has changed.
        let isWholeLibrary = scope.syncEntireLibrary && (scope.spaceLimitBytes ?? 0) <= 0
        let latest = try await database.latestChangeLogSeq(), stats = try await database.fetchLibraryStats()
        if isWholeLibrary, let last = wholeLibraryResponse, last.latest == latest, last.stats == stats, last.response.scope == scope {
            return last.response
        }
        let resolved = try await resolveScopedLibrary(scope: scope)
        let response = SyncScopeResponseMessage(
            scope: scope,
            matchedTrackCount: resolved.tracks.count,
            estimatedTransferBytes: resolved.estimatedTransferBytes,
            skippedUnsupportedCount: resolved.skippedUnsupportedCount,
            skippedUnsupportedSummary: resolved.skippedUnsupportedSummary,
            selection: scope.selectionMark(for: resolved.tracks.lazy.map(\.id), limitLeftSongsOut: resolved.limitLeftSongsOut)
        )
        if isWholeLibrary { wholeLibraryResponse = (latest, stats, response) }
        return response
    }

    // MARK: - SyncServerHandler Implementation

    public func didPairPeer(_ result: SyncPairingResult) async {
        guard !isShuttingDown else { return }
        _ = try? await withTrackedSyncActivity(peerID: result.peerID) {
            pairingPort = nil
            if let activeListener = listener, let latestPort = await activeListener.syncPort {
                syncPort = latestPort
            }
            let newPeer = SyncPeerRecord(
                peerID: result.peerID,
                displayName: result.displayName,
                deviceModel: result.deviceModel,
                appliedBatchIDs: Array(fallbackAppliedBatchIDs[result.peerID] ?? []),
                scope: defaultScopeForNewPeers,
                pairedAt: result.pairedAt
            )
            let saved = try? await database.updateSyncPeer(peerID: result.peerID, orInsert: newPeer) {
                $0.displayName = result.displayName
                $0.deviceModel = result.deviceModel
                $0.pairedAt = result.pairedAt
            }
            let record = saved ?? newPeer
            telemetry.lastActivityAt = Date()
            await emitTelemetry()
            await onPeerPaired?(record)
        }
    }

    public func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        let peerID = hello.peerID.isEmpty ? fromPeerID : hello.peerID
        stoppedPeers.remove(peerID) // Every sync begins with this.
        return try await withTrackedSyncActivity(peerID: peerID) {
            let peer = try await database.updateSyncPeer(peerID: peerID) {
                if !hello.displayName.isEmpty { $0.displayName = hello.displayName }
                if !hello.deviceModel.isEmpty { $0.deviceModel = hello.deviceModel }
                $0.lastSyncAt = Date()
            }
            if let peer {
                telemetry.activePeerName = peer.displayName
            } else {
                telemetry.activePeerName = hello.displayName.isEmpty ? peerID : hello.displayName
            }
            telemetry.activePeerID = peerID
            telemetry.connectedPeerIDs.insert(peerID)
            telemetry.storageFullNotice = nil
            telemetry.storageFullPeerID = nil
            telemetry.lastActivityAt = Date()
            await emitTelemetry()

            let latestSeq = try await database.latestChangeLogSeq()
            return SyncHelloMessage(
                peerID: serverPeerID,
                displayName: serverDisplayName,
                deviceModel: serverDeviceModel,
                protocolVersion: SyncWireConstants.protocolVersion,
                capabilities: ["tcp-pool", "quic", "aac256", "studio-sync"],
                latestChangeSeq: latestSeq,
                availableStorageBytes: nil
            )
        }
    }

    public func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        let peerID = req.peerID.isEmpty ? fromPeerID : req.peerID
        return try await withTrackedSyncActivity(peerID: peerID) {
            let peer = try await database.fetchSyncPeer(peerID: peerID)
            let scope = peer?.scope ?? defaultScopeForNewPeers
            return try await computeScopeResponse(for: scope)
        }
    }

    public func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        let peerID = req.peerID.isEmpty ? fromPeerID : req.peerID
        return try await withTrackedSyncActivity(peerID: peerID) {
            try await updatePeerScope(peerID: peerID, scope: req.scope)
        }
    }

    public func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        try await withTrackedSyncActivity(peerID: fromPeerID) {
            try await handleChangeLogBody(req, fromPeerID: fromPeerID)
        }
    }

    private func handleChangeLogBody(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        try refuseIfStopped(fromPeerID)
        let peer = try await database.fetchSyncPeer(peerID: fromPeerID)
        let scope = peer?.scope ?? defaultScopeForNewPeers
        let latestSeq = try await database.latestChangeLogSeq()

        if let cursor = req.snapshotCursor, cursor.hasPrefix("2|") {
            return try await handlePlaylistPart(cursor: cursor, scope: scope, latestSeq: latestSeq)
        }

        if let cursor = req.snapshotCursor {
            return try await handleSnapshotPage(
                cursor: cursor,
                req: req,
                peerID: fromPeerID,
                scope: scope,
                latestSeq: latestSeq
            )
        }

        if req.afterSeq > 0 {
            return try await handleIncrementalChangeLog(
                req: req,
                peerID: fromPeerID,
                scope: scope,
                latestSeq: latestSeq
            )
        }

        // Initial sync (`afterSeq == 0`): return full scoped track & playlist snapshot + deduplicated album artwork hashes.
        let resolved = try await resolveScopedLibrary(scope: scope)
        let rawEntries = try await database.fetchChangeLog(afterSeq: 0, limit: req.limit + 1)
        let hasMore = rawEntries.count > req.limit
        let entries = Array(rawEntries.prefix(req.limit))

        let preparedTracks = try await backfillContentHashesAndAlbumArtwork(for: resolved.tracks)

        await rememberServed(hasMore ? (entries.last?.seq ?? latestSeq) : latestSeq, toPeerID: fromPeerID)

        telemetry.activePeerID = fromPeerID
        telemetry.connectedPeerIDs.insert(fromPeerID)
        telemetry.totalTracks = preparedTracks.count
        telemetry.completedTracks = 0
        completedTrackHashesInBurst.removeAll()
        telemetry.lastActivityAt = Date()
        await emitTelemetry()

        let studioPayload = await studioCustomisationProvider?()
        let served = try await playlistsForServing(resolved.manualPlaylists)

        return SyncChangeLogResponseMessage(
            entries: entries,
            latestSeq: latestSeq,
            hasMore: hasMore,
            tracks: preparedTracks,
            manualPlaylists: served.playlists,
            smartPlaylists: Self.withoutFolders(resolved.smartPlaylists),
            studioCustomisation: studioPayload,
            playlistSnapshots: served.snapshots
        )
    }

    /// Returns one page of everything in scope: playlist entries first, then tracks, in a stable order that the
    /// cursor points into. The first page also carries the change log and the playlists themselves.
    private func handleSnapshotPage(
        cursor: String,
        req: SyncChangeLogRequestMessage,
        peerID: String,
        scope: SyncScopeConfiguration,
        latestSeq: Int64
    ) async throws -> SyncChangeLogResponseMessage {
        let resolved = try await resolveScopedLibrary(scope: scope)
        let served = try await playlistsForServing(resolved.manualPlaylists)
        let inParts = req.acceptsPlaylistParts == true ? Self.playlistsInParts(served.snapshots) : []
        let playlistItems = served.snapshots
            .flatMap { snapshot -> [(key: String, snapshot: SyncPlaylistSnapshot)] in
                let key = "0|\(snapshot.playlistID.uuidString)"
                guard inParts.contains(snapshot.playlistID) else { return [(key: key, snapshot: snapshot)] }
                return snapshot.parts().enumerated().map { (key: key + String(format: "|%06d", $0.offset), snapshot: $0.element) }
            }
            .filter { $0.key > cursor }
            .sorted { $0.key < $1.key }
        let trackItems = resolved.tracks
            .map { (key: "1|\(AlbumGrouper.canonicalAlbumKey(for: $0))|\($0.id.uuidString)", track: $0) }
            .filter { $0.key > cursor }
            .sorted { $0.key < $1.key }

        let head: SyncChangeLogResponseMessage
        if cursor.isEmpty {
            let (entries, hasMore) = try await changesBesidesSnapshot(
                of: Set(resolved.tracks.lazy.map(\.id)), afterSeq: req.afterSeq, upTo: latestSeq, limit: req.limit
            )
            await rememberServed(hasMore ? (entries.last?.seq ?? latestSeq) : latestSeq, toPeerID: peerID)
            telemetry.totalTracks = resolved.tracks.count
            telemetry.completedTracks = 0
            completedTrackHashesInBurst.removeAll()
            head = SyncChangeLogResponseMessage(
                entries: entries,
                latestSeq: latestSeq,
                hasMore: hasMore,
                // All playlists are in this first page, so together they could be too long as well.
                manualPlaylists: req.acceptsPlaylistParts == true
                    ? Self.withoutSongs(served.playlists, in: Set(served.playlists.map(\.id))) : served.playlists,
                smartPlaylists: Self.withoutFolders(resolved.smartPlaylists),
                studioCustomisation: await studioCustomisationProvider?()
            )
        } else {
            head = SyncChangeLogResponseMessage(entries: [], latestSeq: latestSeq)
        }
        telemetry.activePeerID = peerID
        telemetry.connectedPeerIDs.insert(peerID)
        telemetry.lastActivityAt = Date()
        await emitTelemetry()

        let encoder = SyncFrame.makeJSONEncoder()
        var usedBytes = try encoder.encode(head).count
        var pageSnapshots: [SyncPlaylistSnapshot] = []
        var pageTracks: [Track] = []
        var lastKey: String?
        var nextCursor: String?

        for item in playlistItems {
            let bytes = try encoder.encode(item.snapshot).count + 1
            if lastKey != nil, usedBytes + bytes > maxChangeLogPageBytes {
                nextCursor = lastKey
                break
            }
            pageSnapshots.append(item.snapshot)
            usedBytes += bytes
            lastKey = item.key
        }

        // Tracks are hashed on first use, so prepare them in small batches and stop once the page is full.
        var index = 0
        while nextCursor == nil, index < trackItems.count {
            try refuseIfStopped(peerID)
            stayAwake()
            let batch = trackItems[index..<min(index + 100, trackItems.count)]
            var prepared = try await backfillContentHashesAndAlbumArtwork(for: batch.map { $0.track })
            // The library list leaves the lyrics out. Without them here, lyrics that are not in the file (the default)
            // would only reach the phone after the next change to the song.
            let withLyrics = try await database.fetchTracks(
                ids: prepared.filter { $0.hasLyricsFlag == true }.map(\.id), includeBlobs: true
            )
            let lyricsByID = Dictionary(withLyrics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for position in prepared.indices {
                guard let full = lyricsByID[prepared[position].id] else { continue }
                prepared[position].lyricsPlain = full.lyricsPlain
                prepared[position].lyricsSyncedLRC = full.lyricsSyncedLRC
            }
            for (item, track) in zip(batch, prepared) {
                let bytes = try encoder.encode(track).count + 1
                if lastKey != nil, usedBytes + bytes > maxChangeLogPageBytes {
                    nextCursor = lastKey
                    break
                }
                pageTracks.append(track)
                usedBytes += bytes
                lastKey = item.key
            }
            index += batch.count
        }

        return SyncChangeLogResponseMessage(
            entries: head.entries,
            latestSeq: head.latestSeq,
            hasMore: head.hasMore,
            tracks: pageTracks,
            manualPlaylists: head.manualPlaylists,
            smartPlaylists: head.smartPlaylists,
            studioCustomisation: head.studioCustomisation,
            playlistSnapshots: pageSnapshots,
            nextSnapshotCursor: nextCursor
        )
    }

    /// Playlists too long for one message. The phone gets them in parts.
    private static func playlistsInParts(_ snapshots: [SyncPlaylistSnapshot]) -> Set<UUID> {
        Set(snapshots.filter { $0.entries.count > SyncPlaylistSnapshot.maxEntriesInPart }.map(\.playlistID))
    }

    private static func withoutSongs(_ playlists: [ManualPlaylist], in ids: Set<UUID>) -> [ManualPlaylist] {
        playlists.map { playlist in
            guard ids.contains(playlist.id) else { return playlist }
            var short = playlist
            short.trackIDs = []
            return short
        }
    }

    /// The parts of changed playlists, one for each request: `2|<playlists>|<number of the part>`.
    private func handlePlaylistPart(
        cursor: String, scope: SyncScopeConfiguration, latestSeq: Int64
    ) async throws -> SyncChangeLogResponseMessage {
        let fields = cursor.split(separator: "|")
        guard fields.count == 3, let index = Int(fields[2]), index >= 0 else {
            return SyncChangeLogResponseMessage(entries: [], latestSeq: latestSeq)
        }
        let ids = fields[1].split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            .filter { scope.syncEntireLibrary || scope.manualPlaylistIDs.contains($0) }
        let served = try await playlistsForServing(try await database.fetchManualPlaylists(ids: ids))
        let parts = served.snapshots.sorted { $0.playlistID.uuidString < $1.playlistID.uuidString }.flatMap { $0.parts() }
        guard index < parts.count else { return SyncChangeLogResponseMessage(entries: [], latestSeq: latestSeq) }
        let next = index + 1 < parts.count ? "2|\(fields[1])|" + String(format: "%06d", index + 1) : nil
        return SyncChangeLogResponseMessage(
            entries: [], latestSeq: latestSeq, playlistSnapshots: [parts[index]], nextSnapshotCursor: next
        )
    }

    /// The change log that goes with a full snapshot, without the songs the snapshot brings anyway. Each of them has
    /// several entries in a library that is in use, and the phone would fetch all songs again for every one of them.
    /// The last entry always stays, a phone recognises this library by it. Later changes than `latestSeq` are left to the
    /// next sync, because the pages may have passed the place of the song by then.
    private func changesBesidesSnapshot(
        of trackIDs: Set<UUID>, afterSeq: Int64, upTo latestSeq: Int64, limit: Int
    ) async throws -> (entries: [ChangeLogEntry], hasMore: Bool) {
        var kept: [ChangeLogEntry] = []
        var cursor = afterSeq
        while cursor < latestSeq {
            let part = try await database.fetchChangeLog(afterSeq: cursor, limit: SyncChangeLogRequestMessage.maxLimit)
            guard let last = part.last else { break }
            for entry in part where entry.seq <= latestSeq {
                if entry.entityType == .track, entry.seq < latestSeq,
                   let id = UUID(uuidString: entry.entityID), trackIDs.contains(id) { continue }
                if kept.count == limit { return (kept, true) }
                kept.append(entry)
            }
            cursor = last.seq
        }
        return (kept, false)
    }

    /// Notes how far a phone has been told about changes. An unpaired phone is not brought back.
    private func rememberServed(_ seq: Int64, toPeerID peerID: String) async {
        _ = try? await database.updateSyncPeer(peerID: peerID) {
            $0.lastOutSeq = seq
            $0.lastSyncAt = Date()
        }
    }

    /// The phone has no playlist folders, and its database refuses a playlist in a folder it does not know.
    private static func withoutFolders(_ playlists: [SmartPlaylist]) -> [SmartPlaylist] {
        playlists.map { var playlist = $0; playlist.folderID = nil; return playlist }
    }

    /// The playlists sent to a phone, outside their folders as above, read again together with their entry-level snapshots. Remembering what was sent is
    /// what lets a later removal on this Mac be told apart from a track the phone added.
    private func playlistsForServing(
        _ playlists: [ManualPlaylist]
    ) async throws -> (playlists: [ManualPlaylist], snapshots: [SyncPlaylistSnapshot]) {
        guard !playlists.isEmpty else { return ([], []) }
        await playlistTurn.begin()
        defer { playlistTurn.end() }
        let current = try await database.fetchManualPlaylists(ids: playlists.map(\.id))
        var changed = false
        let snapshots = current.map { playlist -> SyncPlaylistSnapshot in
            let snapshot = Self.localPlaylistSnapshot(
                playlistID: playlist.id, cached: playlistSnapshotsByID[playlist.id], stored: playlist, serverPeerID: serverPeerID
            )
            if playlistSnapshotsByID[playlist.id] != snapshot {
                playlistSnapshotsByID[playlist.id] = snapshot
                changed = true
            }
            return snapshot
        }
        if changed { persistPlaylistSnapshots() }
        return (current.map { var playlist = $0; playlist.folderID = nil; return playlist }, snapshots)
    }

    /// Fast O(changed) incremental delta path so 1 changed rating in 50,000 tracks responds in milliseconds.
    private func handleIncrementalChangeLog(
        req: SyncChangeLogRequestMessage,
        peerID: String,
        scope: SyncScopeConfiguration,
        latestSeq: Int64
    ) async throws -> SyncChangeLogResponseMessage {
        // Lyrics and other large fields can push a full page past the frame limit, so send fewer changes then.
        var limit = req.limit
        var response = try await makeIncrementalChangeLog(
            afterSeq: req.afterSeq, limit: limit, scope: scope, latestSeq: latestSeq,
            acceptsPlaylistParts: req.acceptsPlaylistParts == true
        )
        while response.entries.count > 1,
              try SyncFrame.makeJSONEncoder().encode(response).count > maxChangeLogPageBytes {
            limit = response.entries.count / 2
            response = try await makeIncrementalChangeLog(
                afterSeq: req.afterSeq, limit: limit, scope: scope, latestSeq: latestSeq,
                acceptsPlaylistParts: req.acceptsPlaylistParts == true
            )
        }

        await rememberServed(response.hasMore ? (response.entries.last?.seq ?? latestSeq) : latestSeq, toPeerID: peerID)

        telemetry.activePeerID = peerID
        telemetry.connectedPeerIDs.insert(peerID)
        telemetry.lastActivityAt = Date()
        await emitTelemetry()

        return response
    }

    private func makeIncrementalChangeLog(
        afterSeq: Int64,
        limit: Int,
        scope: SyncScopeConfiguration,
        latestSeq: Int64,
        acceptsPlaylistParts: Bool
    ) async throws -> SyncChangeLogResponseMessage {
        let rawEntries = try await database.fetchChangeLog(afterSeq: afterSeq, limit: limit + 1)
        let hasMore = rawEntries.count > limit
        let entries = Array(rawEntries.prefix(limit))

        var changedTrackIDs: [UUID] = []
        var seenTrackIDs = Set<UUID>()
        var changedManualIDs: [UUID] = []
        var seenManualIDs = Set<UUID>()
        var changedSmartIDs: [UUID] = []
        var seenSmartIDs = Set<UUID>()

        for entry in entries where entry.op != .delete {
            switch entry.entityType {
            case .track:
                if let id = UUID(uuidString: entry.entityID), seenTrackIDs.insert(id).inserted {
                    changedTrackIDs.append(id)
                }
            case .manualPlaylist:
                if let id = UUID(uuidString: entry.entityID), seenManualIDs.insert(id).inserted {
                    changedManualIDs.append(id)
                }
            case .smartPlaylist:
                if let id = UUID(uuidString: entry.entityID), seenSmartIDs.insert(id).inserted {
                    changedSmartIDs.append(id)
                }
            case .artwork:
                break
            }
        }

        // Fetch ONLY changed tracks (O(changed) point lookup in SQLite!)
        let fetchedTracks: [Track]
        if changedTrackIDs.isEmpty {
            fetchedTracks = []
        } else {
            fetchedTracks = try await database.fetchTracks(ids: changedTrackIDs, includeBlobs: true)
        }

        // Filter changed tracks against peer scope without scanning 50,000 rows whenever possible
        let scopedChangedTracks: [Track]
        if fetchedTracks.isEmpty {
            scopedChangedTracks = []
        } else if scope.syncEntireLibrary {
            scopedChangedTracks = fetchedTracks.filter {
                !$0.isOffline && SupportedMobileFormats.isSupported(format: MacSyncTranscodeCache.resolvedFormat(for: $0))
            }
        } else {
            let needsFullScopeSets = !scope.smartPlaylistIDs.isEmpty
                || (scope.includeMostPlayedCount ?? 0) > 0
                || (scope.includeRecentlyAddedCount ?? 0) > 0
            if needsFullScopeSets {
                let fullScoped = try await resolveScopedLibrary(scope: scope)
                let allowedIDs = Set(fullScoped.tracks.map(\.id))
                scopedChangedTracks = fetchedTracks.filter { allowedIDs.contains($0.id) }
            } else {
                var manualTrackIDs = Set<UUID>()
                if !scope.manualPlaylistIDs.isEmpty {
                    let allManual = try await database.fetchManualPlaylists()
                    for pl in allManual where scope.manualPlaylistIDs.contains(pl.id) {
                        manualTrackIDs.formUnion(pl.trackIDs)
                    }
                }
                scopedChangedTracks = fetchedTracks.filter { track in
                    guard !track.isOffline else { return false }
                    return scope.includes(
                        track: track,
                        manualPlaylistTrackIDs: manualTrackIDs
                    )
                }
            }
        }

        var leftOutByLimit = Set<UUID>()
        if (scope.spaceLimitBytes ?? 0) > 0, !scopedChangedTracks.isEmpty {
            let chosen = Set(try await resolveScopedLibrary(scope: scope).tracks.map(\.id))
            leftOutByLimit = Set(scopedChangedTracks.map(\.id)).subtracting(chosen)
        }

        let preparedTracks = try await backfillContentHashesAndAlbumArtwork(for: scopedChangedTracks)

        var manualPlaylists: [ManualPlaylist] = []
        for pid in changedManualIDs {
            if scope.syncEntireLibrary || scope.manualPlaylistIDs.contains(pid),
               let pl = try await database.fetchManualPlaylist(id: pid) {
                manualPlaylists.append(pl)
            }
        }

        var smartPlaylists: [SmartPlaylist] = []
        for spid in changedSmartIDs {
            if scope.syncEntireLibrary || scope.smartPlaylistIDs.contains(spid),
               let sp = try await database.fetchSmartPlaylist(id: spid) {
                smartPlaylists.append(sp)
            }
        }

        let studioPayload = await studioCustomisationProvider?()
        let served = try await playlistsForServing(manualPlaylists)
        let inParts = acceptsPlaylistParts ? Self.playlistsInParts(served.snapshots) : []
        let partsOf = inParts.map(\.uuidString).sorted().joined(separator: ",")

        return SyncChangeLogResponseMessage(
            entries: entries,
            latestSeq: latestSeq,
            hasMore: hasMore,
            tracks: preparedTracks,
            manualPlaylists: Self.withoutSongs(served.playlists, in: inParts),
            smartPlaylists: Self.withoutFolders(smartPlaylists),
            studioCustomisation: studioPayload,
            playlistSnapshots: served.snapshots.filter { !inParts.contains($0.playlistID) },
            nextSnapshotCursor: inParts.isEmpty ? nil : "2|\(partsOf)|000000",
            leftOutByLimit: leftOutByLimit
        )
    }

    public func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        let peerID = req.originDeviceID.isEmpty ? fromPeerID : req.originDeviceID
        return try await withTrackedSyncActivity(peerID: peerID) {
            await pushTurn.begin()
            defer { pushTurn.end() }
            return try await handleMutationPushBody(req, fromPeerID: fromPeerID)
        }
    }

    private func handleMutationPushBody(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        if let hook = onBeforeMutationPushCommitForTesting {
            await hook()
        }
        let peerID = req.originDeviceID.isEmpty ? fromPeerID : req.originDeviceID
        let peer = try await database.fetchSyncPeer(peerID: peerID)

        var appliedBatchSet = Set(peer?.appliedBatchIDs ?? [])
        if let fallbackSet = fallbackAppliedBatchIDs[peerID] {
            appliedBatchSet.formUnion(fallbackSet)
        }

        // Strict batchID idempotency: never double-count play deltas or replay already-applied batches.
        if appliedBatchSet.contains(req.batchID) {
            let latestSeq = try await database.latestChangeLogSeq()
            return SyncMutationAckMessage(
                batchID: req.batchID,
                alreadyApplied: true,
                appliedCount: 0,
                serverLatestSeq: latestSeq
            )
        }

        // 1.-3. Plays & skips, ratings and hearts.
        // Plays are the only additive part of a batch, so they get their own marker: if a later step fails and the
        // phone sends the batch again, the plays are not added a second time.
        let playsMarkerID = Self.deterministicID(from: "plays|\(req.batchID.uuidString)")
        var plays: SyncPlayDeltaBatch?
        if !req.playDeltas.isEmpty, !appliedBatchSet.contains(playsMarkerID) {
            plays = SyncPlayDeltaBatch(
                batchID: req.batchID,
                originDeviceID: peerID,
                // Bounded, because an absurd count from another device would overflow the addition.
                entries: req.playDeltas.map {
                    SyncPlayCountDelta(
                        trackID: $0.trackID,
                        playCountDelta: min($0.playCountDelta, 1_000_000),
                        skipCountDelta: min($0.skipCountDelta, 1_000_000),
                        lastPlayed: $0.lastPlayed
                    )
                }
            )
        }
        let stats = try await database.applyPushedStats(
            peerID: peerID,
            localOriginDeviceID: serverPeerID,
            plays: plays,
            playsMarkerID: playsMarkerID,
            ratingUpdates: req.ratingUpdates,
            lovedUpdates: req.lovedUpdates
        )
        if plays != nil {
            fallbackAppliedBatchIDs[peerID, default: []].insert(playsMarkerID)
        }
        var appliedCount = stats.changedCount

        // 4. Operation/entry-level manual playlist merges, deletions, and smart playlist sync
        var playlistsMerged = 0
        if !req.playlistSnapshots.isEmpty {
            await playlistTurn.begin()
            defer { playlistTurn.end() }
            for remoteSnap in req.playlistSnapshots {
                let cached = playlistSnapshotsByID[remoteSnap.playlistID], serverPeerID = serverPeerID
                let mergedSnap = try await database.mergeManualPlaylist(
                    id: remoteSnap.playlistID, originDeviceID: peerID
                ) { stored -> (playlist: ManualPlaylist, result: SyncPlaylistSnapshot) in
                    let localSnap = Self.localPlaylistSnapshot(
                        playlistID: remoteSnap.playlistID, cached: cached, stored: stored, remote: remoteSnap,
                        serverPeerID: serverPeerID
                    )
                    let merged = SyncMergeEngine.mergePlaylist(local: localSnap, remote: remoteSnap)
                    var playlist = merged.toManualPlaylist(dateCreated: stored?.dateCreated ?? merged.metadataUpdatedAt)
                    playlist.folderID = stored?.folderID
                    return (playlist, merged)
                }
                playlistSnapshotsByID[mergedSnap.playlistID] = mergedSnap
                playlistsMerged += 1
                appliedCount += 1
            }
            persistPlaylistSnapshots()
        }

        if !req.deletedManualPlaylistIDs.isEmpty {
            await playlistTurn.begin()
            defer { playlistTurn.end() }
            let mutatedIDs = Set(req.playlistSnapshots.map(\.playlistID))
            for deletedID in req.deletedManualPlaylistIDs where !mutatedIDs.contains(deletedID) {
                try await database.deleteManualPlaylist(id: deletedID, originDeviceID: peerID)
                playlistSnapshotsByID.removeValue(forKey: deletedID)
                playlistsMerged += 1
                appliedCount += 1
            }
            persistPlaylistSnapshots()
        }

        for remoteSmart in req.smartPlaylists {
            guard try await database.upsertSmartPlaylistUnlessOlder(remoteSmart, originDeviceID: peerID) else { continue }
            playlistsMerged += 1
            appliedCount += 1
        }

        if !req.deletedSmartPlaylistIDs.isEmpty {
            let mutatedSmartIDs = Set(req.smartPlaylists.map(\.id))
            for deletedSmartID in req.deletedSmartPlaylistIDs where !mutatedSmartIDs.contains(deletedSmartID) {
                try await database.deleteSmartPlaylist(id: deletedSmartID, originDeviceID: peerID)
                playlistsMerged += 1
                appliedCount += 1
            }
        }

        // 5. Tag edits respecting Mac's active TagWritePolicy (Read-Only vs Safe Tag Writing)
        var tagEditItems: [MacSyncedTagEditItem] = []
        var wroteAudioFilesToDisk = false
        var tagWriteError: String?
        if !req.tagEdits.isEmpty {
            let writePolicy = await tagWritePolicyProvider()
            for tagEdit in req.tagEdits {
                // Persist mobile-edited cover art bytes into Mac's artwork cache BEFORE track-existence checks,
                // so deduplicated album cover bytes carried on a deleted track still populate sibling tracks.
                // Verify SHA-256 matches the declared artwork hash so a client cannot overwrite an existing hash with unrelated bytes.
                if tagEdit.artworkRemoved != true,
                   let hash = tagEdit.artworkHash, !hash.isEmpty,
                   let artBytes = tagEdit.artworkData, !artBytes.isEmpty,
                   artBytes.count <= 2_500_000,
                   SyncSHA256.hashData(artBytes).caseInsensitiveCompare(hash) == .orderedSame {
                    try? await database.saveArtwork(
                        hash: hash,
                        mimeType: tagEdit.artworkMimeType ?? "image/jpeg",
                        width: max(0, tagEdit.artworkWidth ?? 0),
                        height: max(0, tagEdit.artworkHeight ?? 0),
                        data: artBytes
                    )
                }
            }
            // Read as late as possible, so that what was done on this Mac during the steps above is part of it.
            var workingTracks = Dictionary(
                try await database.fetchTracks(ids: Array(Set(req.tagEdits.map(\.trackID))), includeBlobs: true).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var changingEdits: [SyncTrackTagEdit] = []
            for tagEdit in req.tagEdits {
                guard let currentTrack = workingTracks[tagEdit.trackID] else { continue }
                let outcome = SyncMergeEngine.mergeTagEdit(
                    local: currentTrack,
                    localOriginDeviceID: serverPeerID,
                    history: (try? await database.fetchTagEditTimes(trackID: currentTrack.id)) ?? [:],
                    incoming: tagEdit,
                    writePolicy: writePolicy
                )
                if outcome.didChange {
                    workingTracks[currentTrack.id] = outcome.mergedTrack
                    tagEditItems.append(MacSyncedTagEditItem(
                        originalTrack: currentTrack,
                        outcome: outcome,
                        writePolicy: writePolicy
                    ))
                    changingEdits.append(tagEdit)
                    appliedCount += 1
                }
            }

            if !tagEditItems.isEmpty {
                if let onTagEditsMerged {
                    do {
                        try await onTagEditsMerged(tagEditItems)
                        wroteAudioFilesToDisk = tagEditItems.contains { $0.outcome.shouldWriteToAudioFile }
                    } catch let error as SyncErrorMessage where error.retryable {
                        throw error
                    } catch {
                        // A file that can't be written now (read-only, offline, disk full) would fail on every
                        // retry too. Keep the edits in the library and report it instead.
                        try await database.applyPushedTagEdits(
                            changingEdits, peerID: peerID, localOriginDeviceID: serverPeerID, writePolicy: writePolicy
                        )
                        tagWriteError = error.localizedDescription
                    }
                } else {
                    // Standalone server path (e.g. headless tests without AppState): strictly enforce policy.
                    let diskEligible = tagEditItems.filter {
                        $0.outcome.shouldWriteToAudioFile
                            && $0.writePolicy == .canWriteTags
                            && $0.outcome.mergedTrack.cueSheetPath == nil
                            && $0.outcome.mergedTrack.cueTrackNumber == nil
                    }
                    var newHashes: [UUID: String] = [:]
                    if !diskEligible.isEmpty {
                        let writer = SafeTagWriter(
                            snapshotDirectory: stateDirectory.appendingPathComponent("SyncTagSnapshots", isDirectory: true),
                            backupRawFiles: false
                        )
                        do {
                            _ = try writer.writeTracks(
                                diskEligible.map(\.outcome.mergedTrack),
                                baseTracksByID: Dictionary(
                                    diskEligible.map { ($0.originalTrack.id, $0.originalTrack) },
                                    uniquingKeysWith: { first, _ in first }
                                ),
                                policy: .canWriteTags,
                                operationName: String(localized: "iPhone Sync Tag Edit")
                            )
                            wroteAudioFilesToDisk = true
                        } catch {
                            tagWriteError = error.localizedDescription
                        }
                        if wroteAudioFilesToDisk {
                            for track in diskEligible.map(\.outcome.mergedTrack) {
                                guard let hash = try? SyncSHA256.hashFile(at: URL(fileURLWithPath: track.filePath)) else { continue }
                                newHashes[track.id] = hash
                                sha256ToTrackID[hash] = track.id
                            }
                        }
                    }
                    try await database.applyPushedTagEdits(
                        changingEdits, peerID: peerID, localOriginDeviceID: serverPeerID, writePolicy: writePolicy,
                        contentSHA256ByID: newHashes
                    )
                }
                for (edit, item) in zip(changingEdits, tagEditItems) {
                    try? await database.noteFieldDates(
                        of: edit, fields: item.outcome.appliedFields, merged: item.outcome.mergedTrack, peerID: peerID
                    )
                }
            }
        }

        // 6. Optional cross-device Studio Customisation sync (LWW by timestamp)
        var studioCustomisationUpdated = false
        if let incomingStudio = req.studioCustomisation,
           let handler = onStudioCustomisationReceived {
            studioCustomisationUpdated = await handler(incomingStudio)
            if studioCustomisationUpdated {
                appliedCount += 1
            }
        }

        // Record batchID atomically so retries can never replay this batch.
        fallbackAppliedBatchIDs[peerID, default: []].insert(req.batchID)
        _ = try? await database.recordAppliedSyncBatch(peerID: peerID, batchID: req.batchID)

        let latestSeq = try await database.latestChangeLogSeq()

        telemetry.activePeerID = peerID
        telemetry.connectedPeerIDs.insert(peerID)
        telemetry.lastActivityAt = Date()
        await emitTelemetry()

        if appliedCount > 0 {
            let summary = MacSyncMutationSummary(
                peerID: peerID,
                batchID: req.batchID,
                playsAdded: stats.playsAdded,
                skipsAdded: stats.skipsAdded,
                ratingsUpdated: stats.ratingsUpdated,
                lovedUpdated: stats.lovedUpdated,
                playlistsMerged: playlistsMerged,
                tagEditsApplied: tagEditItems.count,
                wroteAudioFilesToDisk: wroteAudioFilesToDisk,
                tagWriteError: tagWriteError,
                studioCustomisationUpdated: studioCustomisationUpdated
            )
            await onLibraryDidMutate?(summary)
        }

        return SyncMutationAckMessage(
            batchID: req.batchID,
            alreadyApplied: false,
            appliedCount: appliedCount,
            serverLatestSeq: latestSeq
        )
    }

    public func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        try await withTrackedSyncActivity(peerID: fromPeerID, keepIdleWindow: true) {
            try await handleFileChunkBody(req, fromPeerID: fromPeerID)
        }
    }

    private func handleFileChunkBody(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        try refuseIfStopped(fromPeerID)
        stayAwake()
        let track = try await resolveTrack(forContentSHA256: req.contentSHA256)

        // If transcoding lossless -> AAC 256, check whether SQLite artwork_cache has a cover to preserve.
        var artworksOverride: [EmbeddedArtwork]? = nil
        if MacSyncTranscodeCache.shouldTranscode(track: track, preferAAC256: req.preferAAC256),
           let artHash = track.artworkHash, !artHash.isEmpty,
           let cached = try? await database.fetchArtwork(hash: artHash) {
            artworksOverride = [
                EmbeddedArtwork(
                    kind: .frontCover,
                    mimeType: cached.mimeType,
                    width: cached.width,
                    height: cached.height,
                    data: cached.data
                )
            ]
        }

        let prepared = try await transcodeCache.prepareFile(
            for: track,
            sourceContentSHA256: req.contentSHA256,
            preferAAC256: req.preferAAC256,
            artworksOverride: artworksOverride
        )

        let reader = try FileChunkReader(
            fileURL: prepared.servedFileURL,
            contentSHA256: req.contentSHA256,
            servedFileSHA256: prepared.exportedContentSHA256,
            isTranscodedAAC256: prepared.isTranscodedAAC256
        )
        let response = try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)

        // Update live transfer telemetry
        let now = CFAbsoluteTimeGetCurrent()
        throughputSamples.append((now, Int64(response.chunkData.count)))
        let windowCutoff = now - 3.0
        throughputSamples.removeAll { $0.timestamp < windowCutoff }
        let windowBytes = throughputSamples.reduce(Int64(0)) { $0 + $1.bytes }
        let windowSpan = max(0.25, now - (throughputSamples.first?.timestamp ?? now))

        telemetry.activePeerID = fromPeerID
        telemetry.connectedPeerIDs.insert(fromPeerID)
        telemetry.isSyncing = true
        telemetry.currentTrackTitle = track.displayTitle
        telemetry.bytesPerSecond = Double(windowBytes) / windowSpan
        telemetry.lastActivityAt = Date()
        if response.meta.isEOF {
            if completedTrackHashesInBurst.insert(req.contentSHA256).inserted {
                telemetry.completedTracks += 1
                if telemetry.totalTracks < telemetry.completedTracks {
                    telemetry.totalTracks = telemetry.completedTracks
                }
            }
        }
        scheduleTelemetryIdleReset()
        await emitTelemetry()

        return response
    }

    public func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        try await withTrackedSyncActivity(peerID: fromPeerID, keepIdleWindow: true) {
            try await handleArtworkBody(req, fromPeerID: fromPeerID)
        }
    }

    private func handleArtworkBody(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        try refuseIfStopped(fromPeerID)
        if let cached = try await database.fetchArtwork(hash: req.artworkSHA256) {
            let meta = SyncArtworkMeta(
                artworkSHA256: cached.hash,
                mimeType: cached.mimeType,
                width: cached.width,
                height: cached.height,
                byteCount: cached.data.count
            )
            return SyncArtworkResponseMessage(meta: meta, imageData: cached.data)
        }

        // Fallback: locate a track referencing this artwork hash, extract embedded front cover, and cache in SQLite.
        // Every album of an imported library may come here, so the whole library must not be read each time.
        for match in try await database.fetchTracks(artworkHash: req.artworkSHA256, limit: 4) {
            let sourceURL = URL(fileURLWithPath: match.filePath)
            if let extracted = (try? MetadataIO.extractArtworks(from: sourceURL))?.first {
                let info = ArtworkManager.inspectImage(extracted.data)
                let mime = info?.mimeType ?? extracted.mimeType
                let width = info?.width ?? extracted.width
                let height = info?.height ?? extracted.height
                try? await database.saveArtwork(
                    hash: req.artworkSHA256,
                    mimeType: mime,
                    width: width,
                    height: height,
                    data: extracted.data
                )
                let meta = SyncArtworkMeta(
                    artworkSHA256: req.artworkSHA256,
                    mimeType: mime,
                    width: width,
                    height: height,
                    byteCount: extracted.data.count
                )
                return SyncArtworkResponseMessage(meta: meta, imageData: extracted.data)
            }
        }

        throw SyncErrorMessage(code: .artworkNotFound, message: String(localized: "Artwork not found for \(req.artworkSHA256)."))
    }

    public func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {
        guard !isShuttingDown else { return }
        telemetry.activePeerID = fromPeerID
        // H6b: Never clear `isSyncing` while another sync RPC is actively running.
        if activeSyncRPCs == 0 {
            telemetry.isSyncing = false
            telemetry.bytesPerSecond = 0
        }
        telemetry.storageFullNotice = notice
        telemetry.storageFullPeerID = fromPeerID
        telemetry.lastActivityAt = Date()
        await emitTelemetry()
    }

    // MARK: - StudioLink Remote Control, Metering, Handoff & SKS3 Sidecar Sync

    public func handleStudioLinkControl(
        _ command: StudioLinkControlCommand,
        fromPeerID: String
    ) async throws -> StudioLinkMeterPayload? {
        try await withTrackedSyncActivity(peerID: fromPeerID) {
            if let onStudioLinkControl {
                return try await onStudioLinkControl(command, fromPeerID)
            }
            return StudioLinkMeterPayload(
                controlAck: StudioLinkControlAck(
                    accepted: false,
                    errorMessage: String(localized: "Studio Link control handler is not available.")
                )
            )
        }
    }

    public func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload {
        try await withTrackedSyncActivity(peerID: fromPeerID) {
            if let studioLinkMetersProvider {
                return try await studioLinkMetersProvider(fromPeerID)
            }
            return StudioLinkMeterPayload()
        }
    }

    public func handleStudioLinkHandoff(
        _ payload: StudioLinkHandoffPayload,
        fromPeerID: String
    ) async throws -> StudioLinkHandoffPayload {
        try await withTrackedSyncActivity(peerID: fromPeerID) {
            if let onStudioLinkHandoff {
                return try await onStudioLinkHandoff(payload, fromPeerID)
            }
            return StudioLinkHandoffPayload(
                originDeviceName: serverDisplayName,
                controlAck: StudioLinkControlAck(
                    accepted: false,
                    errorMessage: String(localized: "Studio Link handoff handler is not available.")
                )
            )
        }
    }

    public func handleSidecarSync(
        _ bundle: SKS3SidecarBundle,
        fromPeerID: String
    ) async throws -> SKS3SidecarBundle {
        try await withTrackedSyncActivity(peerID: fromPeerID) {
            let (allowedTrackIDs, allowedAlbumKeys, includeLibraryWideRecords) = try await resolveSidecarScope(
                forPeerID: fromPeerID
            )
            guard let known = bundle.knownMark, onSidecarSync == nil || albumNotesProvider != nil else {
                return try await mergeSidecar(
                    bundle, fromPeerID: fromPeerID, allowedTrackIDs: allowedTrackIDs, allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWideRecords
                )
            }
            let before = try await database.sidecarMark(
                albumNotes: await albumNotesProvider?() ?? [], trackIDs: allowedTrackIDs, albumKeys: allowedAlbumKeys
            )
            // A phone that was here before knows all plays up to then.
            let last = try await database.lastPlay(ofMark: known, trackIDs: allowedTrackIDs)
            if bundle.isQuestion { return SKS3SidecarBundle(originDeviceID: serverPeerID, mark: last == nil ? "" : before) }
            var bundle = bundle
            if last == nil { bundle.knownMark = nil }
            var answer = try await mergeSidecar(
                bundle, fromPeerID: fromPeerID, allowedTrackIDs: allowedTrackIDs, allowedAlbumKeys: allowedAlbumKeys,
                includeLibraryWideRecords: includeLibraryWideRecords, playsAfter: last
            )
            // Only when nothing has changed meanwhile, the mark stands for exactly what is in the answer.
            let after = try await database.sidecarMark(
                albumNotes: await albumNotesProvider?() ?? [], trackIDs: allowedTrackIDs, albumKeys: allowedAlbumKeys
            )
            answer.mark = last == nil && !known.isEmpty ? "" : after == before ? after : nil
            return answer
        }
    }

    private func mergeSidecar(
        _ bundle: SKS3SidecarBundle, fromPeerID: String, allowedTrackIDs: Set<UUID>?, allowedAlbumKeys: Set<String>?,
        includeLibraryWideRecords: Bool, playsAfter last: Int64? = nil
    ) async throws -> SKS3SidecarBundle {
        let localBundle = try await database.fetchLocalSidecarBundle(
            originDeviceID: serverPeerID,
            albumNotes: [],
            playsAfter: onSidecarSync == nil ? last : .max
        )
        let allowedByKind = SidecarMergeEngine.allowedEntityIDsByKind(
            from: localBundle,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys
        )
        var scopedIncoming = SidecarMergeEngine.filter(
            bundle: bundle,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: includeLibraryWideRecords,
            allowedEntityIDsByKind: allowedByKind
        )

        scopedIncoming.knownMark = bundle.knownMark
        if let onSidecarSync {
            let rawExport = try await onSidecarSync(
                scopedIncoming,
                fromPeerID,
                allowedTrackIDs,
                allowedAlbumKeys,
                includeLibraryWideRecords
            )
            return SidecarMergeEngine.filter(
                bundle: rawExport,
                allowedTrackIDs: allowedTrackIDs,
                allowedAlbumKeys: allowedAlbumKeys,
                includeLibraryWideRecords: includeLibraryWideRecords,
                allowedEntityIDsByKind: allowedByKind
            )
        }

        // Direct-SQLite fallback when no AppState callback is attached (e.g., headless server or unit tests):
        // enforces full peer scope, timestamp-precedence + link/tombstone merge, durable play-event dedup,
        // and single-transaction atomic commit without swallowing errors.
        let merged = SidecarMergeEngine.merge(local: localBundle, incoming: scopedIncoming)
        try await database.applyMergedSidecarBundle(
            merged,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: includeLibraryWideRecords
        )

        var exportBundle = merged
        exportBundle.originDeviceID = serverPeerID
        return SidecarMergeEngine.filter(
            bundle: exportBundle,
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: includeLibraryWideRecords,
            allowedEntityIDsByKind: allowedByKind
        )
    }

    private func resolveSidecarScope(
        forPeerID peerID: String
    ) async throws -> (allowedTrackIDs: Set<UUID>?, allowedAlbumKeys: Set<String>?, includeLibraryWideRecords: Bool) {
        // P0 #2: Fail closed when a peer is not registered in SQLite (never fall back to unscoped defaultScopeForNewPeers).
        guard let peer = try await database.fetchSyncPeer(peerID: peerID) else {
            return (allowedTrackIDs: Set<UUID>(), allowedAlbumKeys: Set<String>(), includeLibraryWideRecords: false)
        }
        let scope = peer.scope
        if scope.syncEntireLibrary && scope.spaceLimitBytes == nil {
            return (allowedTrackIDs: nil, allowedAlbumKeys: nil, includeLibraryWideRecords: true)
        }
        let resolved = try await resolveScopedLibrary(scope: scope)
        let allowedTrackIDs = Set(resolved.tracks.map(\.id))
        let allowedAlbumKeys = Set(resolved.tracks.map { AlbumGrouper.canonicalAlbumKey(for: $0) })
        return (
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: false
        )
    }

    // MARK: - Scope Resolution & Lazy Content Hashing

    public func resolveScopedLibrary(scope: SyncScopeConfiguration) async throws -> MacResolvedSyncScope {
        let allTracks = try await database.fetchAllTracks().filter { !$0.isOffline }
        let allManualPlaylists = try await database.fetchManualPlaylists()
        let allSmartPlaylists = try await database.fetchSmartPlaylists()
        let virtualTags = (try? await database.fetchVirtualTags()) ?? VirtualTagDefinition.builtIns
        let sources = (try? await database.fetchSources()) ?? []
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        let selectedManualPlaylists: [ManualPlaylist] = scope.syncEntireLibrary
            ? allManualPlaylists
            : allManualPlaylists.filter { scope.manualPlaylistIDs.contains($0.id) }
        let manualTrackIDs = Set(selectedManualPlaylists.flatMap(\.trackIDs))

        let selectedSmartPlaylists: [SmartPlaylist] = scope.syncEntireLibrary
            ? allSmartPlaylists
            : allSmartPlaylists.filter { scope.smartPlaylistIDs.contains($0.id) }
        var smartTrackIDs = Set<UUID>()
        for sp in selectedSmartPlaylists {
            let evaluated = smartPlaylistEvaluator.evaluate(
                sp,
                tracks: allTracks,
                virtualTagDefinitions: virtualTags,
                sourceNames: sourceNames,
                // Drawing other songs each time would send new ones at every sync until the phone is full.
                randomSeed: sp.syncRandomSeed,
                manualPlaylists: allManualPlaylists,
                smartPlaylists: allSmartPlaylists
            )
            for t in evaluated {
                smartTrackIDs.insert(t.id)
            }
        }

        var mostPlayedTrackIDs = Set<UUID>()
        if let count = scope.includeMostPlayedCount, count > 0 {
            let supported = allTracks.filter {
                SupportedMobileFormats.isSupported(format: MacSyncTranscodeCache.resolvedFormat(for: $0))
            }
            let ranked = supported.sorted { lhs, rhs in
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.rating != rhs.rating { return lhs.rating > rhs.rating }
                let lDate = lhs.lastPlayed ?? .distantPast
                let rDate = rhs.lastPlayed ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            mostPlayedTrackIDs = Set(ranked.prefix(count).map(\.id))
        }

        var recentlyAddedTrackIDs = Set<UUID>()
        if let count = scope.includeRecentlyAddedCount, count > 0 {
            let supported = allTracks.filter {
                SupportedMobileFormats.isSupported(format: MacSyncTranscodeCache.resolvedFormat(for: $0))
            }
            let ranked = supported.sorted { lhs, rhs in
                if lhs.dateAdded != rhs.dateAdded { return lhs.dateAdded > rhs.dateAdded }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            recentlyAddedTrackIDs = Set(ranked.prefix(count).map(\.id))
        }

        let normalizedArtists = Set(scope.artistNames.map { AlbumGrouper.normalizeGroupingToken($0) })
        var matchedSupported: [Track] = []
        var skippedDSD = 0
        var skippedWMA = 0
        var skippedOther = 0

        for track in allTracks {
            let format = MacSyncTranscodeCache.resolvedFormat(for: track)
            if SupportedMobileFormats.isSupported(format: format) {
                if scope.includes(
                    track: track,
                    manualPlaylistTrackIDs: manualTrackIDs,
                    smartPlaylistTrackIDs: smartTrackIDs,
                    mostPlayedTrackIDs: mostPlayedTrackIDs,
                    recentlyAddedTrackIDs: recentlyAddedTrackIDs
                ) {
                    matchedSupported.append(track)
                }
            } else {
                // Check whether this unsupported track would have matched the user's scope so we report it honestly.
                let wouldMatch: Bool
                if scope.syncEntireLibrary {
                    wouldMatch = true
                } else if manualTrackIDs.contains(track.id) || smartTrackIDs.contains(track.id) {
                    wouldMatch = true
                } else if !scope.albumKeys.isEmpty && scope.albumKeys.contains(AlbumGrouper.canonicalAlbumKey(for: track)) {
                    wouldMatch = true
                } else if !normalizedArtists.isEmpty {
                    let albumArtist = AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track))
                    wouldMatch = normalizedArtists.contains(albumArtist)
                        || track.artists.contains(where: { normalizedArtists.contains(AlbumGrouper.normalizeGroupingToken($0)) })
                } else {
                    wouldMatch = false
                }

                if wouldMatch {
                    switch format {
                    case .dsf, .dff: skippedDSD += 1
                    case .wma: skippedWMA += 1
                    default: skippedOther += 1
                    }
                }
            }
        }

        // Apply space limit deterministically if configured.
        let finalTracks: [Track]
        let totalEstimatedBytes: Int64
        if let limitBytes = scope.spaceLimitBytes, limitBytes > 0 {
            let prioritized = matchedSupported.sorted { lhs, rhs in
                if lhs.isLoved != rhs.isLoved { return lhs.isLoved }
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.dateAdded != rhs.dateAdded { return lhs.dateAdded > rhs.dateAdded }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            var kept: [Track] = []
            var running: Int64 = 0
            for track in prioritized {
                let est = MacSyncTranscodeCache.estimateTransferBytes(
                    for: track,
                    saveSpaceAAC256: scope.saveSpaceTranscodeAAC256
                )
                if running + est <= limitBytes {
                    kept.append(track)
                    running += est
                }
            }
            finalTracks = kept
            totalEstimatedBytes = running
        } else {
            finalTracks = matchedSupported
            totalEstimatedBytes = matchedSupported.reduce(Int64(0)) { sum, track in
                sum + MacSyncTranscodeCache.estimateTransferBytes(
                    for: track,
                    saveSpaceAAC256: scope.saveSpaceTranscodeAAC256
                )
            }
        }

        let skippedCount = skippedDSD + skippedWMA + skippedOther
        let skippedSummary = Self.formatSkippedUnsupportedSummary(
            dsdCount: skippedDSD,
            wmaCount: skippedWMA,
            otherCount: skippedOther
        )

        return MacResolvedSyncScope(
            tracks: finalTracks,
            manualPlaylists: selectedManualPlaylists,
            smartPlaylists: selectedSmartPlaylists,
            estimatedTransferBytes: totalEstimatedBytes,
            skippedUnsupportedCount: skippedCount,
            skippedUnsupportedSummary: skippedSummary,
            limitLeftSongsOut: finalTracks.count < matchedSupported.count
        )
    }

    /// Lazily backfills missing `contentSHA256` into SQLite and deduplicates album cover artwork hashes
    /// once per canonical album (never once per song).
    private func backfillContentHashesAndAlbumArtwork(for tracks: [Track]) async throws -> [Track] {
        guard !tracks.isEmpty else { return [] }

        var result = tracks
        // Track canonical album artwork hash once per album so all tracks of an album share one deduplicated hash.
        var albumArtworkHashByKey: [String: String] = [:]
        var inspectedAlbumKeys = Set<String>()

        for idx in result.indices {
            var track = result[idx]
            // The phone has no music folders of the Mac, and its database refuses a song in a folder it does not know.
            track.sourceID = nil
            let fileURL = URL(fileURLWithPath: track.filePath)

            // 1. Lazy contentSHA256 backfill (cached in SQLite so subsequent syncs are O(1) without hashing)
            if let existingSHA = track.contentSHA256, !existingSHA.isEmpty {
                sha256ToTrackID[existingSHA] = track.id
            } else if FileManager.default.fileExists(atPath: fileURL.path) {
                if let computed = try? SyncSHA256.hashFile(at: fileURL) {
                    track.contentSHA256 = computed
                    sha256ToTrackID[computed] = track.id
                    try? await database.updateTrackContentSHA256(trackID: track.id, sha256: computed)
                }
            }

            // 2. Deduplicated album artwork hash (resolved & cached ONCE per album, not per song)
            let albumKey = AlbumGrouper.canonicalAlbumKey(for: track)
            if let knownHash = albumArtworkHashByKey[albumKey] {
                if track.artworkHash == nil || track.artworkHash?.isEmpty == true {
                    track.artworkHash = knownHash
                }
            } else if let existingArtHash = track.artworkHash, !existingArtHash.isEmpty {
                albumArtworkHashByKey[albumKey] = existingArtHash
                inspectedAlbumKeys.insert(albumKey)
            } else if !inspectedAlbumKeys.contains(albumKey) {
                inspectedAlbumKeys.insert(albumKey)
                if FileManager.default.fileExists(atPath: fileURL.path),
                   let embedded = (try? MetadataIO.extractArtworks(from: fileURL))?.first,
                   let info = ArtworkManager.inspectImage(embedded.data) {
                    try? await database.saveArtwork(
                        hash: info.sha256,
                        mimeType: info.mimeType,
                        width: info.width,
                        height: info.height,
                        data: embedded.data
                    )
                    albumArtworkHashByKey[albumKey] = info.sha256
                    track.artworkHash = info.sha256
                    track.artworkWidth = info.width
                    track.artworkHeight = info.height
                    track.hasFrontCover = true
                }
            }

            result[idx] = track
        }

        // Second pass to ensure earlier tracks in an album inherit the canonical album hash if discovered on a later track
        for idx in result.indices {
            if result[idx].artworkHash == nil || result[idx].artworkHash?.isEmpty == true {
                let albumKey = AlbumGrouper.canonicalAlbumKey(for: result[idx])
                if let hash = albumArtworkHashByKey[albumKey] {
                    result[idx].artworkHash = hash
                }
            }
        }

        return result
    }

    private func resolveTrack(forContentSHA256 contentSHA256: String) async throws -> Track {
        if let direct = try await database.fetchTrack(contentSHA256: contentSHA256) {
            sha256ToTrackID[contentSHA256] = direct.id
            return direct
        }
        if let cachedID = sha256ToTrackID[contentSHA256],
           let byID = try await database.fetchTrack(id: cachedID) {
            return byID
        }
        throw SyncErrorMessage(code: .fileNotFound, message: String(localized: "No track found for content hash \(contentSHA256)."))
    }

    // MARK: - Playlist Snapshot Helpers

    /// The entries of a playlist as this Mac has it: `cached` from the last sync plus the edits made here since.
    /// When the Mac quit between saving a phone's songs and saving their entries, those songs have no entry here, but the
    /// phone sends them again with theirs (`remote`). They must take that one, or the playlist would hold them twice.
    private static func localPlaylistSnapshot(
        playlistID: UUID,
        cached: SyncPlaylistSnapshot?,
        stored: ManualPlaylist?,
        remote: SyncPlaylistSnapshot? = nil,
        serverPeerID: String
    ) -> SyncPlaylistSnapshot {
        guard let stored else {
            return cached ?? SyncPlaylistSnapshot(
                playlistID: playlistID,
                name: "",
                description: "",
                metadataUpdatedAt: .distantPast,
                originDeviceID: serverPeerID,
                entries: []
            )
        }
        var spare: [UUID: [SyncPlaylistEntry]] = [:]
        if let remote {
            let known = Set(cached?.entries.map(\.entryID) ?? [])
            spare = Dictionary(grouping: remote.entries.filter { !$0.isDeleted && !known.contains($0.entryID) }, by: \.trackID)
        }

        if var cached {
            if !spare.isEmpty {
                var live = Dictionary(cached.liveTrackIDs.map { ($0, 1) }, uniquingKeysWith: +)
                for trackID in stored.trackIDs {
                    if let count = live[trackID], count > 0 {
                        live[trackID] = count - 1
                    } else if let entry = spare[trackID]?.popLast() {
                        cached.entries.append(entry)
                    }
                }
            }
            // Both were equal after the last sync, so any difference is an edit made on this Mac. Comparing the
            // contents instead of dates also catches it when the phone's clock runs ahead.
            return cached.reconciled(with: stored, originDeviceID: serverPeerID)
        }

        let entries: [SyncPlaylistEntry] = stored.trackIDs.enumerated().map { idx, tid in
            let ownID = deterministicEntryID(playlistID: playlistID, trackID: tid, position: idx)
            let isKnownThere = remote?.entries.contains { $0.entryID == ownID } ?? false
            return SyncPlaylistEntry(
                entryID: isKnownThere ? ownID : spare[tid]?.popLast()?.entryID ?? ownID,
                trackID: tid,
                orderKey: Double(idx + 1) * 1000.0,
                addedAt: stored.dateCreated,
                updatedAt: stored.dateModified,
                originDeviceID: serverPeerID
            )
        }
        return SyncPlaylistSnapshot(
            playlistID: playlistID,
            name: stored.name,
            description: stored.description,
            metadataUpdatedAt: stored.dateModified,
            originDeviceID: serverPeerID,
            entries: entries
        )
    }

    private static func deterministicEntryID(playlistID: UUID, trackID: UUID, position: Int) -> UUID {
        deterministicID(from: "\(playlistID.uuidString)|\(trackID.uuidString)|\(position)")
    }

    private static func deterministicID(from material: String) -> UUID {
        let hex = SyncSHA256.hashData(Data(material.utf8))
        let chars = Array(hex.prefix(32))
        let uuidStr = "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
        return UUID(uuidString: uuidStr) ?? UUID()
    }

    private func persistPlaylistSnapshots() {
        let url = stateDirectory.appendingPathComponent("playlist-sync-snapshots.json")
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let array = Array(playlistSnapshotsByID.values)
        if let data = try? JSONEncoder().encode(array) {
            try? data.write(to: url, options: [.atomic])
        }
    }

    private static func loadPlaylistSnapshots(in dir: URL) -> [UUID: SyncPlaylistSnapshot] {
        let url = dir.appendingPathComponent("playlist-sync-snapshots.json")
        guard let data = try? Data(contentsOf: url),
              let array = try? JSONDecoder().decodeStored([SyncPlaylistSnapshot].self, from: data) else {
            return [:]
        }
        return Dictionary(array.map { ($0.playlistID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Telemetry & Utilities

    private func ensureListener() -> SyncServerListener {
        if let existing = listener {
            return existing
        }
        let bridge = MacServerHandlerBridge(
            server: self,
            serverPeerID: serverPeerID,
            serverDisplayName: serverDisplayName,
            serverDeviceModel: serverDeviceModel
        )
        let created = SyncServerListener(handler: bridge, pskStore: pskStore, onUnexpectedStop: { [weak self] error in
            Task { await self?.listenerDidStop(error) }
        })
        self.listener = created
        return created
    }

    private func withTrackedSyncActivity<T>(
        peerID: String,
        keepIdleWindow: Bool = false,
        _ work: () async throws -> T
    ) async throws -> T {
        guard !isShuttingDown else {
            throw SyncErrorMessage(
                code: .internalError,
                message: String(localized: "Mac sync server is shutting down for library switch."),
                retryable: true
            )
        }
        activeSyncRPCs += 1
        idleResetTask?.cancel()
        telemetry.activePeerID = peerID
        telemetry.connectedPeerIDs.insert(peerID)
        telemetry.isSyncing = true
        telemetry.lastActivityAt = Date()
        await emitTelemetry()
        do {
            let value = try await work()
            await finishTrackedSyncRPC(keepIdleWindow: keepIdleWindow)
            return value
        } catch {
            await finishTrackedSyncRPC(keepIdleWindow: keepIdleWindow)
            throw error
        }
    }

    private func finishTrackedSyncRPC(keepIdleWindow: Bool) async {
        activeSyncRPCs = max(0, activeSyncRPCs - 1)
        if activeSyncRPCs == 0 {
            if isShuttingDown {
                idleResetTask?.cancel()
                idleResetTask = nil
                await markTransferIdle()
            } else if keepIdleWindow {
                scheduleTelemetryIdleReset()
            } else {
                await markTransferIdle()
            }
            if activeSyncRPCs == 0 && !shutdownDrainContinuations.isEmpty {
                let waiters = shutdownDrainContinuations
                shutdownDrainContinuations.removeAll()
                for cont in waiters {
                    cont.resume()
                }
            }
        }
    }

    private func scheduleTelemetryIdleReset() {
        guard !isShuttingDown else { return }
        idleResetTask?.cancel()
        idleResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.markTransferIdle()
        }
    }

    private func markTransferIdle() async {
        guard activeSyncRPCs == 0 else { return }
        telemetry.isSyncing = false
        telemetry.bytesPerSecond = 0
        telemetry.currentTrackTitle = nil
        await emitTelemetry()
    }

    private func emitTelemetry() async {
        let snapshot = telemetry
        await onTelemetryChanged?(snapshot)
    }

    private static func formatSkippedUnsupportedSummary(dsdCount: Int, wmaCount: Int, otherCount: Int) -> String? {
        var parts: [String] = []
        if dsdCount > 0 {
            parts.append(countText(dsdCount, "DSD file"))
        }
        if wmaCount > 0 {
            parts.append(countText(wmaCount, "WMA file"))
        }
        if otherCount > 0 {
            parts.append(countText(otherCount, "unsupported file"))
        }
        guard !parts.isEmpty else { return nil }
        let list = parts.formatted(.list(type: .and))
        return String(localized: "Skipped \(list) not supported on iPhone and iPad.")
    }

    private static func loadOrCreateServerPeerID(in dir: URL) -> String {
        let url = dir.appendingPathComponent("mac-sync-peer-id.txt")
        if let existing = try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? created.write(to: url, atomically: true, encoding: .utf8)
        return created
    }

    private static func currentHardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return "Mac" }
        let model = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "Mac" : model
    }
}
#endif
