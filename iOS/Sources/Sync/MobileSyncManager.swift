import Combine
import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif
import SonoKeepCore
import SonoKeepSync

// MARK: - Supporting Models

/// Track queued for explicit user confirmation before removal from this device.
/// Tracks are never silently deleted when they leave a Mac sync scope.
public struct MobilePendingDeletion: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let fileSizeBytes: Int64
    public let reason: String
    public let queuedAt: Date

    public init(
        trackID: UUID,
        title: String,
        artist: String,
        album: String,
        fileSizeBytes: Int64,
        reason: String = "Removed from Mac sync scope",
        queuedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.fileSizeBytes = fileSizeBytes
        self.reason = reason
        self.queuedAt = queuedAt
    }
}

/// Summary returned after completing a sync pass against a paired Mac.
public struct MobileSyncRunSummary: Sendable, Equatable {
    public let peerID: String
    public let pushedMutationsCount: Int
    public let pulledChangeEntriesCount: Int
    public let metadataUpdatedTrackCount: Int
    public let downloadedAudioCount: Int
    public let deduplicatedAudioCount: Int
    public let downloadedArtworkCount: Int
    public let queuedPendingDeletionCount: Int
    public let skippedUnsupportedCount: Int
    public let bytesTransferred: Int64
    public let latestInSeq: Int64
    public let latestOutSeq: Int64

    public init(
        peerID: String,
        pushedMutationsCount: Int,
        pulledChangeEntriesCount: Int,
        metadataUpdatedTrackCount: Int,
        downloadedAudioCount: Int,
        deduplicatedAudioCount: Int,
        downloadedArtworkCount: Int,
        queuedPendingDeletionCount: Int,
        skippedUnsupportedCount: Int,
        bytesTransferred: Int64,
        latestInSeq: Int64,
        latestOutSeq: Int64
    ) {
        self.peerID = peerID
        self.pushedMutationsCount = pushedMutationsCount
        self.pulledChangeEntriesCount = pulledChangeEntriesCount
        self.metadataUpdatedTrackCount = metadataUpdatedTrackCount
        self.downloadedAudioCount = downloadedAudioCount
        self.deduplicatedAudioCount = deduplicatedAudioCount
        self.downloadedArtworkCount = downloadedArtworkCount
        self.queuedPendingDeletionCount = queuedPendingDeletionCount
        self.skippedUnsupportedCount = skippedUnsupportedCount
        self.bytesTransferred = bytesTransferred
        self.latestInSeq = latestInSeq
        self.latestOutSeq = latestOutSeq
    }
}

/// Errors surfaced by `MobileSyncManager`.
public enum MobileSyncClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidSixDigitCode
    case noPairedMac
    case pairedMacNotInRange(String)
    case peerNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSixDigitCode:
            return "Enter the 6-digit code shown on your Mac."
        case .noPairedMac:
            return "Pair with your Mac before syncing."
        case .pairedMacNotInRange(let name):
            return "\(name) is not in range. Open SonoKeep on your Mac on the same Wi-Fi network."
        case .peerNotFound(let peerID):
            return "Paired Mac \(peerID) was not found."
        }
    }
}

// MARK: - Internal Persisted Peer State

private struct MobilePersistedSyncState: Codable, Sendable {
    var localPeerID: String
    var autoSyncEnabled: Bool = true
    var peerMetadata: [String: MobilePeerSyncMetadata] = [:]
    var pendingDeletions: [MobilePendingDeletion] = []
    var playlistSnapshots: [UUID: SyncPlaylistSnapshot] = [:]
}

private struct MobilePeerSyncMetadata: Codable, Sendable {
    var scopeUpdatedAt: Date?
    var hasUnpushedScopeChange: Bool = false
    var lastSyncedScope: SyncScopeConfiguration?
    var pendingOutboundBatchID: UUID?
    var syncedTrackIDs: Set<UUID> = []
    var lastSyncedStudioAppearanceAt: Date?
}

// MARK: - MobileSyncManager (`MobileSyncControlling`)

/// Coordinates iPhone and iPad Wi-Fi Sync with Mac:
/// - Bonjour peer-to-peer discovery (`_sonokeep-sync._tcp`, `includePeerToPeer = true`)
/// - One-time 6-digit code pairing over ephemeral TLS 1.2 PSK + X25519 -> persistent 256-bit Keychain PSK
/// - Debounced automatic incremental delta sync whenever a paired Mac is in range
/// - Bidirectional timestamped LWW scope editing
/// - Two-way play count deltas (idempotent `batchID`), LWW ratings/loved, entry-level playlist merges, and mobile tag edits
/// - Play-as-it-arrives prioritized downloads with `.skpart` resume, SHA-256 verification, and storage-full guards
/// - Zero silent deletion (pending removals require explicit user confirmation)
/// - Foreground screen keep-awake, iOS 26 `BGContinuedProcessingTaskRequest`, and overnight charging top-up
@MainActor
public final class MobileSyncManager: ObservableObject, MobileSyncControlling {

    // MARK: - Published State (`MobileSyncControlling`)

    @Published public private(set) var phase: MobileSyncPhase = .idle {
        didSet {
            if phase != oldValue {
                handlePhaseTransition(to: phase)
            }
        }
    }
    @Published public private(set) var discoveredMacs: [SyncDiscoveredMac] = []
    @Published public private(set) var pairedPeers: [SyncPeerRecord] = []
    @Published public var scope: SyncScopeConfiguration {
        didSet {
            guard scope != oldValue else { return }
            updateForegroundKeepAwake()
        }
    }
    @Published public private(set) var lastSyncDate: Date?

    // MARK: - Extended Published State for UI

    @Published public var autoSyncEnabled: Bool = true {
        didSet {
            persistedState.autoSyncEnabled = autoSyncEnabled
            savePersistedState()
        }
    }
    @Published public private(set) var pendingDeletions: [MobilePendingDeletion] = []
    @Published public private(set) var skippedUnsupportedSummary: String?
    @Published public private(set) var estimatedTransferBytes: Int64 = 0
    @Published public private(set) var matchedTrackCount: Int = 0
    @Published public private(set) var activeCheckpoint: MobileSyncCheckpoint?
    @Published public private(set) var availableAlbumsForScope: [GroupedAlbum] = []
    @Published public private(set) var availableArtistsForScope: [String] = []
    @Published public private(set) var availableManualPlaylistsForScope: [ManualPlaylist] = []
    @Published public private(set) var availableSmartPlaylistsForScope: [SmartPlaylist] = []

    // MARK: - Dependencies

    public let database: LibraryDatabase
    public let pskStore: any SyncPSKStore
    public let scheduler: MobileSyncScheduler
    public let backgroundTasks: MobileSyncBackgroundTasks
    public let localPeerID: String
    public let localDisplayName: String
    public let localDeviceModel: String

    private let peerBrowser: SyncPeerBrowser
    private let stateFileURL: URL
    private let notificationCenter: NotificationCenter
    private let autoSyncDebounceSeconds: TimeInterval
    private let autoSyncCooldownSeconds: TimeInterval

    private var persistedState: MobilePersistedSyncState
    private var cachedEndpointsByPeerID: [String: NWEndpoint] = [:]
    private var prioritizedTrackIDs: [UUID] = []
    private var activeSyncTask: Task<Void, Never>?
    private var activeSession: SyncClientSession?
    private var activeSyncPeerID: String?
    private var isBackgroundExpirationActive = false
    private var isAppInForeground = true
    private var autoSyncDebounceTask: Task<Void, Never>?
    private var lastAutoSyncCompletedAtByPeer: [String: Date] = [:]
    private var lifecycleTokens: [NSObjectProtocol] = []
    private let studioDefaults: UserDefaults
    private let studioCustomisationProvider: (@Sendable () async -> SyncedStudioCustomisation?)?
    private let onStudioCustomisationReceived: (@Sendable (SyncedStudioCustomisation) async -> Void)?
    #if canImport(UIKit)
    private var legacyBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    // MARK: - Init

    public init(
        database: LibraryDatabase,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        scheduler: MobileSyncScheduler? = nil,
        backgroundTasks: MobileSyncBackgroundTasks? = nil,
        peerBrowser: SyncPeerBrowser = SyncPeerBrowser(),
        stateDirectoryURL: URL = MobileAppGroup.containerURL,
        localPeerID: String? = nil,
        localDisplayName: String? = nil,
        localDeviceModel: String? = nil,
        notificationCenter: NotificationCenter = .default,
        observeAppLifecycle: Bool = true,
        autoSyncDebounceSeconds: TimeInterval = 2.0,
        autoSyncCooldownSeconds: TimeInterval = 15.0,
        studioDefaults: UserDefaults = .standard,
        studioCustomisationProvider: (@Sendable () async -> SyncedStudioCustomisation?)? = nil,
        onStudioCustomisationReceived: (@Sendable (SyncedStudioCustomisation) async -> Void)? = nil
    ) {
        self.database = database
        self.pskStore = pskStore
        self.studioDefaults = studioDefaults
        self.studioCustomisationProvider = studioCustomisationProvider
        self.onStudioCustomisationReceived = onStudioCustomisationReceived
        self.scheduler = scheduler ?? MobileSyncScheduler(
            database: database,
            notificationCenter: notificationCenter
        )
        self.backgroundTasks = backgroundTasks ?? MobileSyncBackgroundTasks()
        self.peerBrowser = peerBrowser
        self.stateFileURL = stateDirectoryURL.appendingPathComponent("mobile-sync-state.json")
        self.notificationCenter = notificationCenter
        self.autoSyncDebounceSeconds = max(0.05, autoSyncDebounceSeconds)
        self.autoSyncCooldownSeconds = max(0, autoSyncCooldownSeconds)

        let loadedState = Self.loadPersistedState(from: self.stateFileURL)
        let resolvedPeerID = localPeerID ?? loadedState?.localPeerID ?? UUID().uuidString
        var state = loadedState ?? MobilePersistedSyncState(localPeerID: resolvedPeerID)
        if let localPeerID {
            state.localPeerID = localPeerID
        }
        self.persistedState = state
        self.localPeerID = state.localPeerID
        self.localDisplayName = localDisplayName ?? Self.defaultDeviceDisplayName()
        self.localDeviceModel = localDeviceModel ?? Self.defaultDeviceModelIdentifier()
        self.scope = SyncScopeConfiguration()
        self.autoSyncEnabled = state.autoSyncEnabled
        self.pendingDeletions = state.pendingDeletions
        self.activeCheckpoint = self.backgroundTasks.checkpointStore.load()

        if let checkpoint = self.activeCheckpoint, !checkpoint.remainingTrackIDs.isEmpty {
            self.phase = .pausedBackground(remaining: checkpoint.remainingTrackIDs.count)
        }

        savePersistedState()
        configureBrowserCallbacks()

        if observeAppLifecycle {
            registerLifecycleObservers()
            registerBackgroundTaskHandlers()
        }

        Task { [weak self] in
            await self?.loadPersistedPeersAndCatalog()
        }
    }

    deinit {
        for token in lifecycleTokens {
            notificationCenter.removeObserver(token)
        }
        peerBrowser.stop()
        autoSyncDebounceTask?.cancel()
        activeSyncTask?.cancel()
    }

    // MARK: - Discovery & Auto-Sync

    public func startDiscovery() {
        peerBrowser.start()
        if case .idle = phase, discoveredMacs.isEmpty {
            phase = .searching
        }
    }

    public func stopDiscovery() {
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        peerBrowser.stop()
        discoveredMacs = []
        if case .searching = phase {
            phase = .idle
        }
    }

    /// Injects discovered Macs directly (used by `SyncPeerBrowser` callbacks and unit tests).
    public func handleDiscoveredMacsUpdate(_ macs: [SyncDiscoveredMac]) {
        discoveredMacs = macs
        for mac in macs {
            cachedEndpointsByPeerID[mac.peerID] = mac.endpoint
        }

        if case .searching = phase, !macs.isEmpty {
            phase = .idle
        }

        scheduleAutoSyncIfEligible(for: macs)
    }

    /// Supplies currently selected or queued track IDs so `MobileSyncScheduler` downloads them first.
    public func setPrioritizedTrackIDs(_ trackIDs: [UUID]) {
        prioritizedTrackIDs = trackIDs
    }

    /// Registers a direct endpoint for a paired peer (useful for loopback tests or reconnect after pairing).
    public func setDirectEndpoint(_ endpoint: NWEndpoint, forPeerID peerID: String) {
        cachedEndpointsByPeerID[peerID] = endpoint
    }

    // MARK: - One-Time 6-Digit Pairing

    public func pair(with mac: SyncDiscoveredMac, sixDigitCode: String) async throws {
        let digits = sixDigitCode.filter(\.isNumber)
        guard digits.count == SyncPairingManager.codeLength else {
            throw MobileSyncClientError.invalidSixDigitCode
        }

        let previousPhase = phase
        phase = .pairing

        do {
            let pairingEndpoint = Self.resolvePairingEndpoint(for: mac)
            let result = try await SyncClientSession.pair(
                with: pairingEndpoint,
                sixDigitCode: digits,
                clientPeerID: localPeerID,
                clientDisplayName: localDisplayName,
                clientDeviceModel: localDeviceModel,
                pskStore: pskStore
            )

            // Store paired peer record in SQLite; the 6-digit code is never stored or reused.
            let initialScope = pairedPeers.isEmpty ? scope : SyncScopeConfiguration()
            let record = SyncPeerRecord(
                peerID: result.peerID,
                displayName: result.displayName,
                deviceModel: result.deviceModel,
                lastInSeq: 0,
                lastOutSeq: 0,
                appliedBatchIDs: [],
                scope: initialScope,
                pairedAt: result.pairedAt,
                lastSyncAt: nil
            )
            try await database.upsertSyncPeer(record)

            // Cache authenticated sync endpoint for immediate post-pairing sync.
            if result.syncPort > 0, case .hostPort(let host, _) = mac.endpoint,
               let syncPort = NWEndpoint.Port(rawValue: result.syncPort) {
                cachedEndpointsByPeerID[result.peerID] = .hostPort(host: host, port: syncPort)
            } else {
                cachedEndpointsByPeerID[result.peerID] = mac.endpoint
            }

            if persistedState.peerMetadata[result.peerID] == nil {
                persistedState.peerMetadata[result.peerID] = MobilePeerSyncMetadata()
                savePersistedState()
            }

            try await reloadPairedPeers()
            phase = .idle
        } catch {
            if case .pairing = phase {
                phase = previousPhase == .searching
                    ? .searching
                    : .error(UserFacingErrorFormatter.format(
                        error,
                        fallback: "Could not pair with this Mac. Try again."
                    ))
            }
            throw error
        }
    }

    // MARK: - Unpair

    public func unpair(peerID: UUID) async {
        let targetString = pairedPeers.first(where: {
            $0.peerID.caseInsensitiveCompare(peerID.uuidString) == .orderedSame
        })?.peerID ?? peerID.uuidString
        await unpair(peerIDString: targetString)
    }

    public func unpair(peerIDString: String) async {
        if activeSyncPeerID == peerIDString {
            cancelSync()
        }
        try? pskStore.deletePSK(forPeerID: peerIDString)
        try? await database.deleteSyncPeer(peerID: peerIDString)
        cachedEndpointsByPeerID.removeValue(forKey: peerIDString)
        persistedState.peerMetadata.removeValue(forKey: peerIDString)
        lastAutoSyncCompletedAtByPeer.removeValue(forKey: peerIDString)
        savePersistedState()

        if activeCheckpoint?.peerID == peerIDString {
            backgroundTasks.checkpointStore.clear()
            activeCheckpoint = nil
        }

        try? await reloadPairedPeers()
        if pairedPeers.isEmpty {
            await backgroundTasks.updateOvernightTopUpSchedule(enabled: false)
        }
        phase = .idle
    }

    // MARK: - Bidirectional Scope Editing

    public func updateScope(_ newScope: SyncScopeConfiguration) async {
        scope = newScope
        if case .storageFull = phase {
            phase = .idle
        }
        await backgroundTasks.updateOvernightTopUpSchedule(enabled: newScope.allowOvernightChargingTopUp)
        updateForegroundKeepAwake()

        guard var primaryPeer = pairedPeers.first else {
            return
        }

        primaryPeer.scope = newScope
        try? await database.upsertSyncPeer(primaryPeer)
        try? await reloadPairedPeers()

        var meta = persistedState.peerMetadata[primaryPeer.peerID] ?? MobilePeerSyncMetadata()
        meta.scopeUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: meta.scopeUpdatedAt)
        meta.hasUnpushedScopeChange = true
        persistedState.peerMetadata[primaryPeer.peerID] = meta
        savePersistedState()

        // Push scope immediately if the paired Mac is currently reachable and we are not mid-sync.
        guard !isActivelySyncing, let endpoint = resolveSyncEndpoint(forPeerID: primaryPeer.peerID) else {
            return
        }

        let session = SyncClientSession(
            endpoint: endpoint,
            serverPeerID: primaryPeer.peerID,
            clientPeerID: localPeerID,
            pskStore: pskStore
        )
        do {
            try await session.connect(timeoutSeconds: 8.0)
            defer { Task { await session.disconnect() } }
            let resp = try await session.updateScope(newScope)
            applyScopeResponse(resp, forPeerID: primaryPeer.peerID, markSynced: true)
        } catch {
            // Leave `hasUnpushedScopeChange = true` so the next sync pushes this scope via LWW.
        }
    }

    // MARK: - Sync Orchestration

    public func syncNow() async {
        await syncNow(preferredPeerIDString: nil)
    }

    public func syncNow(preferredPeerID: UUID?) async {
        await syncNow(preferredPeerIDString: preferredPeerID?.uuidString)
    }

    public func syncNow(preferredPeerIDString: String?) async {
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil

        if isActivelySyncing {
            return
        }

        do {
            try await reloadPairedPeers()
        } catch {
            phase = .error(UserFacingErrorFormatter.format(
                error,
                fallback: "Could not load paired Macs."
            ))
            return
        }

        guard let peer = selectTargetPeerForSync(preferredPeerID: preferredPeerIDString) else {
            phase = .error(MobileSyncClientError.noPairedMac.localizedDescription)
            return
        }

        guard let endpoint = resolveSyncEndpoint(forPeerID: peer.peerID) else {
            phase = .error(MobileSyncClientError.pairedMacNotInRange(peer.displayName).localizedDescription)
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.syncWithPeer(
                    peerID: peer.peerID,
                    endpoint: endpoint,
                    prioritizedTrackIDs: self.prioritizedTrackIDs
                )
            } catch is CancellationError {
                if !self.isBackgroundExpirationActive {
                    self.phase = .idle
                }
            } catch SyncTransferError.storageFull(let required, let available, let shortfall) {
                let needed = shortfall > 0 ? shortfall : max(1, required - available)
                self.phase = .storageFull(neededBytes: needed, availableBytes: available)
            } catch {
                if !self.isBackgroundExpirationActive {
                    self.phase = .error(UserFacingErrorFormatter.format(
                        error,
                        fallback: "Could not finish syncing with your Mac. Try again."
                    ))
                }
            }
        }
        activeSyncTask = task
        await task.value
        activeSyncTask = nil
    }

    public func cancelSync() {
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        isBackgroundExpirationActive = false
        activeSyncTask?.cancel()
        activeSyncTask = nil
        if let session = activeSession {
            activeSession = nil
            Task { await session.disconnect() }
        }
        activeSyncPeerID = nil
        backgroundTasks.restoreIdleTimer()
        backgroundTasks.finishContinuedTask(success: false)
        endLegacyBackgroundTaskIfNeeded()
        if case .syncing = phase {
            phase = .idle
        }
    }

    /// Executes a complete authenticated two-way sync pass against `peerID` at `endpoint`.
    /// 1. Connects over TLS 1.2 PSK using the persistent 256-bit Keychain key.
    /// 2. Exchanges `hello` and reconciles bidirectional scope via timestamped LWW.
    /// 3. Pushes local play deltas (idempotent `batchID`), LWW ratings/loved, merged playlists, and mobile tag edits.
    /// 4. Pulls Mac `change_log` deltas since `lastInSeq`, merging metadata without re-downloading audio on tag-only edits.
    /// 5. Queues out-of-scope / removed tracks for explicit user confirmation (zero silent deletion).
    /// 6. Runs `MobileSyncScheduler` so prioritized tracks arrive and become playable immediately with `.skpart` resume.
    @discardableResult
    public func syncWithPeer(
        peerID: String,
        endpoint: NWEndpoint,
        prioritizedTrackIDs overridePriorityIDs: [UUID]? = nil
    ) async throws -> MobileSyncRunSummary {
        guard var peer = try await database.fetchSyncPeer(peerID: peerID) else {
            throw MobileSyncClientError.peerNotFound(peerID)
        }

        cachedEndpointsByPeerID[peerID] = endpoint
        activeSyncPeerID = peerID
        isBackgroundExpirationActive = false

        let session = SyncClientSession(
            endpoint: endpoint,
            serverPeerID: peerID,
            clientPeerID: localPeerID,
            pskStore: pskStore
        )
        activeSession = session

        phase = .syncing(completed: 0, total: 0, bytesPerSecond: 0, currentTrackTitle: nil)
        updateForegroundKeepAwake()

        defer {
            activeSession = nil
            activeSyncPeerID = nil
            backgroundTasks.restoreIdleTimer()
            endLegacyBackgroundTaskIfNeeded()
            Task { await session.disconnect() }
        }

        do {
            try await session.connect(timeoutSeconds: 15.0)
            try Task.checkCancellation()

            // 1. Hello handshake
            let localLatestSeq = try await database.latestChangeLogSeq()
            let availableBytes = scheduler.currentVolumeAvailableBytes()
            _ = try await session.hello(SyncHelloMessage(
                peerID: localPeerID,
                displayName: localDisplayName,
                deviceModel: localDeviceModel,
                latestChangeSeq: localLatestSeq,
                availableStorageBytes: availableBytes
            ))
            try Task.checkCancellation()

            // 2. Bidirectional LWW scope sync
            let negotiatedScope = try await reconcileScope(session: session, peer: &peer)
            try Task.checkCancellation()

            // 3. Push mobile changes since lastOutSeq (idempotent batchID)
            let prePushLocalSeq = try await database.latestChangeLogSeq()
            let pushedCount = try await pushOutboundMutations(
                session: session,
                peer: &peer,
                upToLocalSeq: prePushLocalSeq
            )
            try Task.checkCancellation()

            // 4. Pull Mac change_log deltas since lastInSeq
            let pullOutcome = try await pullRemoteChanges(session: session, peer: &peer)
            try Task.checkCancellation()

            // 5. Execute prioritized play-as-it-arrives audio & artwork transfer
            let effectivePriorityIDs = overridePriorityIDs ?? self.prioritizedTrackIDs
            let plan = try await scheduler.buildPlan(
                incomingTracks: pullOutcome.tracksNeedingAudioOrCommit,
                preferAAC256: negotiatedScope.saveSpaceTranscodeAAC256,
                prioritizedTrackIDs: effectivePriorityIDs
            )

            if !plan.skippedUnsupportedTracks.isEmpty {
                skippedUnsupportedSummary = Self.formatUnsupportedSummary(tracks: plan.skippedUnsupportedTracks)
            }

            let totalToTransfer = plan.tracks.count
            if totalToTransfer > 0 {
                phase = .syncing(
                    completed: 0,
                    total: totalToTransfer,
                    bytesPerSecond: 0,
                    currentTrackTitle: plan.tracks.first?.track.displayTitle
                )
                backgroundTasks.updateContinuedTaskProgress(
                    completed: 0,
                    total: totalToTransfer,
                    currentTrackTitle: plan.tracks.first?.track.displayTitle
                )
            }

            let execution = try await scheduler.execute(
                plan: plan,
                session: session,
                peerID: peerID,
                scope: negotiatedScope,
                onProgress: { [weak self] progress in
                    guard let manager = self else { return }
                    await MainActor.run {
                        guard !manager.isBackgroundExpirationActive else { return }
                        manager.phase = .syncing(
                            completed: progress.completedTracks,
                            total: progress.totalTracks,
                            bytesPerSecond: progress.bytesPerSecond,
                            currentTrackTitle: progress.currentTrackTitle
                        )
                        manager.backgroundTasks.updateContinuedTaskProgress(
                            completed: progress.completedTracks,
                            total: progress.totalTracks,
                            currentTrackTitle: progress.currentTrackTitle
                        )
                    }
                },
                onTrackCommitted: { [weak self] track, _, _ in
                    guard let manager = self else { return }
                    await MainActor.run {
                        var meta = manager.persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
                        meta.syncedTrackIDs.insert(track.id)
                        manager.persistedState.peerMetadata[peerID] = meta
                    }
                },
                onCheckpoint: { [weak self] checkpoint in
                    guard let manager = self else { return }
                    await MainActor.run {
                        manager.activeCheckpoint = checkpoint
                        manager.backgroundTasks.checkpointStore.save(checkpoint)
                    }
                }
            )

            // 6. Finalize watermarks and persist peer state
            let postPullLocalSeq = try await database.latestChangeLogSeq()
            peer.lastInSeq = max(peer.lastInSeq, pullOutcome.latestServerSeq)
            peer.lastOutSeq = max(peer.lastOutSeq, postPullLocalSeq)
            peer.lastSyncAt = Date()
            peer.scope = negotiatedScope
            try await database.upsertSyncPeer(peer)

            backgroundTasks.checkpointStore.clear()
            activeCheckpoint = nil
            lastSyncDate = peer.lastSyncAt
            lastAutoSyncCompletedAtByPeer[peerID] = Date()
            savePersistedState()
            try await reloadPairedPeers()
            await refreshScopeCatalog()

            backgroundTasks.finishContinuedTask(success: true)
            phase = .idle

            if pullOutcome.metadataUpdatedCount > 0 || !execution.committedTrackIDs.isEmpty {
                notificationCenter.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
            }

            return MobileSyncRunSummary(
                peerID: peerID,
                pushedMutationsCount: pushedCount,
                pulledChangeEntriesCount: pullOutcome.entriesCount,
                metadataUpdatedTrackCount: pullOutcome.metadataUpdatedCount,
                downloadedAudioCount: execution.downloadedAudioCount,
                deduplicatedAudioCount: execution.deduplicatedAudioCount,
                downloadedArtworkCount: execution.downloadedArtworkCount,
                queuedPendingDeletionCount: pullOutcome.newlyQueuedDeletionCount,
                skippedUnsupportedCount: execution.skippedUnsupportedCount,
                bytesTransferred: execution.bytesTransferred,
                latestInSeq: peer.lastInSeq,
                latestOutSeq: peer.lastOutSeq
            )
        } catch SyncTransferError.storageFull(let required, let available, let shortfall) {
            let needed = shortfall > 0 ? shortfall : max(1, required - available)
            savePersistedState()
            backgroundTasks.finishContinuedTask(success: false)
            phase = .storageFull(neededBytes: needed, availableBytes: available)
            throw SyncTransferError.storageFull(
                requiredBytes: required,
                availableBytes: available,
                shortfallBytes: needed
            )
        } catch is CancellationError {
            savePersistedState()
            if isBackgroundExpirationActive {
                let remaining = activeCheckpoint?.remainingTrackIDs.count ?? 0
                phase = .pausedBackground(remaining: remaining)
            } else {
                backgroundTasks.finishContinuedTask(success: false)
                phase = .idle
            }
            throw CancellationError()
        } catch {
            savePersistedState()
            if isBackgroundExpirationActive {
                let remaining = activeCheckpoint?.remainingTrackIDs.count ?? 0
                phase = .pausedBackground(remaining: remaining)
                throw CancellationError()
            }
            backgroundTasks.finishContinuedTask(success: false)
            phase = .error(UserFacingErrorFormatter.format(
                error,
                fallback: "Could not finish syncing with your Mac. Try again."
            ))
            throw error
        }
    }

    // MARK: - Explicit-Consent Deletion (Zero Silent Deletes)

    /// Deletes ONLY tracks that the user explicitly confirmed.
    /// Every pending track not included in `consentedTrackIDs` remains protected on device.
    @discardableResult
    public func confirmPendingDeletions(_ consentedTrackIDs: Set<UUID>) async throws -> SyncDeletionDecision {
        let localTrackIDs = Set(try await database.fetchOrderedTrackIDs(onlineOnly: false))
        let pendingIDs = Set(pendingDeletions.map(\.trackID))
        let remotePresentIDs = localTrackIDs.subtracting(pendingIDs)

        let decision = SyncMergeEngine.evaluateDeletions(
            localTrackIDs: localTrackIDs,
            remotePresentTrackIDs: remotePresentIDs,
            explicitlyConsentedDeletions: consentedTrackIDs
        )

        guard !decision.allowedToDelete.isEmpty else {
            return decision
        }

        let deleteSet = Set(decision.allowedToDelete)
        let leftover = try await database.deleteMobileTracks(
            ids: decision.allowedToDelete, managedDirectory: scheduler.musicDirectoryURL
        )

        pendingDeletions.removeAll { deleteSet.contains($0.trackID) }
        persistedState.pendingDeletions = pendingDeletions
        for key in persistedState.peerMetadata.keys {
            persistedState.peerMetadata[key]?.syncedTrackIDs.subtract(deleteSet)
        }
        savePersistedState()

        notificationCenter.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
        await refreshScopeCatalog()
        if leftover > 0 { throw MusicCleanupError(count: leftover) }
        return decision
    }

    /// Dismisses pending removal prompts so the user explicitly keeps those songs on device.
    public func dismissPendingDeletions(_ trackIDsToKeep: Set<UUID>) {
        pendingDeletions.removeAll { trackIDsToKeep.contains($0.trackID) }
        persistedState.pendingDeletions = pendingDeletions
        savePersistedState()
    }

    // MARK: - App Lifecycle & Background Processing Hooks

    public func handleAppDidEnterBackground() {
        isAppInForeground = false
        backgroundTasks.restoreIdleTimer()

        if case .syncing(let completed, let total, _, let title) = phase {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                Task { [weak self] in
                    await self?.backgroundTasks.requestContinuedProcessing(
                        completed: completed,
                        total: total,
                        currentTrackTitle: title
                    )
                }
            } else {
                beginLegacyBackgroundSyncWindowIfNeeded()
            }
            #else
            _ = (completed, total, title)
            beginLegacyBackgroundSyncWindowIfNeeded()
            #endif
        }

        if scope.allowOvernightChargingTopUp && !pairedPeers.isEmpty {
            Task { [weak self] in
                await self?.backgroundTasks.updateOvernightTopUpSchedule(enabled: true)
            }
        }
    }

    public func handleAppDidBecomeActive() {
        isAppInForeground = true
        endLegacyBackgroundTaskIfNeeded()
        updateForegroundKeepAwake()

        if case .pausedBackground = phase {
            if let checkpoint = activeCheckpoint,
               resolveSyncEndpoint(forPeerID: checkpoint.peerID) != nil {
                Task { [weak self] in
                    await self?.syncNow()
                }
            }
        }
    }

    /// Attaches a launched iOS 26 `BGContinuedProcessingTask` (or mock in tests) to the active transfer.
    public func handleContinuedTaskLaunched(_ handle: any MobileContinuedTaskHandle) {
        let completed: Int
        let total: Int
        let currentTitle: String?
        let checkpoint = activeCheckpoint ?? backgroundTasks.checkpointStore.load()
        if case .syncing(let c, let t, _, let title) = phase {
            completed = c
            total = t
            currentTitle = title
        } else if let cp = checkpoint {
            completed = cp.completedTracks
            total = cp.totalTracks
            currentTitle = nil
        } else {
            completed = 0
            total = 0
            currentTitle = nil
        }

        backgroundTasks.attachContinuedTask(
            handle,
            completed: completed,
            total: total,
            currentTrackTitle: currentTitle
        ) { [weak self] in
            self?.handleBackgroundTaskExpiration()
        }
    }

    /// Called by the `BGContinuedProcessingTask` expiration handler: cancels gracefully without removing
    /// `.skpart` progress, persists the latest checkpoint, and transitions to `.pausedBackground`.
    public func handleBackgroundTaskExpiration() {
        isBackgroundExpirationActive = true
        backgroundTasks.restoreIdleTimer()

        let checkpoint = activeCheckpoint ?? backgroundTasks.checkpointStore.load()
        let remaining: Int
        if let cp = checkpoint, !cp.remainingTrackIDs.isEmpty {
            remaining = cp.remainingTrackIDs.count
        } else if case .syncing(let completed, let total, _, _) = phase {
            remaining = max(0, total - completed)
        } else {
            remaining = 0
        }

        if let cp = checkpoint {
            activeCheckpoint = cp
            backgroundTasks.checkpointStore.save(cp)
        }

        activeSyncTask?.cancel()
        if let session = activeSession {
            activeSession = nil
            Task { await session.disconnect() }
        }

        phase = .pausedBackground(remaining: remaining)
        endLegacyBackgroundTaskIfNeeded()
    }

    private func beginLegacyBackgroundSyncWindowIfNeeded() {
        #if canImport(UIKit)
        guard legacyBackgroundTaskID == .invalid else { return }
        legacyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SonoKeepMacSync") { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
        }
        #endif
    }

    private func endLegacyBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard legacyBackgroundTaskID != .invalid else { return }
        let taskID = legacyBackgroundTaskID
        legacyBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
        #endif
    }

    // MARK: - Scope Catalog Refresh

    public func refreshScopeCatalog() async {
        do {
            let albums = try await database.fetchGroupedAlbums(includeOffline: true)
            let manualPlaylists = try await database.fetchManualPlaylists()
            let smartPlaylists = try await database.fetchSmartPlaylists()
            let artistSet = Set(albums.map(\.albumArtist).filter { !$0.isEmpty })
            availableAlbumsForScope = albums
            availableArtistsForScope = artistSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            availableManualPlaylistsForScope = manualPlaylists
            availableSmartPlaylistsForScope = smartPlaylists
        } catch {
            // Keep existing catalog snapshot on transient DB errors.
        }
    }

    // MARK: - Private Two-Way Sync Helpers

    private var isActivelySyncing: Bool {
        if case .syncing = phase { return true }
        return false
    }

    private func reconcileScope(
        session: SyncClientSession,
        peer: inout SyncPeerRecord
    ) async throws -> SyncScopeConfiguration {
        let meta = persistedState.peerMetadata[peer.peerID] ?? MobilePeerSyncMetadata()
        let remoteResp = try await session.getScope()

        if meta.hasUnpushedScopeChange {
            let macUnchangedSinceLastSync = (meta.lastSyncedScope == remoteResp.scope)
            let localIsNewer = (meta.scopeUpdatedAt ?? .distantPast) >= (peer.lastSyncAt ?? .distantPast)
            if macUnchangedSinceLastSync || localIsNewer {
                let updatedResp = try await session.updateScope(peer.scope)
                applyScopeResponse(updatedResp, forPeerID: peer.peerID, markSynced: true)
                peer.scope = updatedResp.scope
                return updatedResp.scope
            }
        }

        // Pull Mac scope directly via LWW when there is no newer local scope edit.
        applyScopeResponse(remoteResp, forPeerID: peer.peerID, markSynced: true)
        peer.scope = remoteResp.scope
        return remoteResp.scope
    }

    private func applyScopeResponse(
        _ resp: SyncScopeResponseMessage,
        forPeerID peerID: String,
        markSynced: Bool
    ) {
        scope = resp.scope
        matchedTrackCount = resp.matchedTrackCount
        estimatedTransferBytes = resp.estimatedTransferBytes
        if resp.skippedUnsupportedCount > 0 {
            skippedUnsupportedSummary = resp.skippedUnsupportedSummary
                ?? "Skipped \(resp.skippedUnsupportedCount) unsupported files (DSD or WMA)."
        }

        if markSynced {
            var meta = persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
            meta.hasUnpushedScopeChange = false
            meta.lastSyncedScope = resp.scope
            persistedState.peerMetadata[peerID] = meta
            savePersistedState()
        }

        Task { [weak self] in
            await self?.backgroundTasks.updateOvernightTopUpSchedule(enabled: resp.scope.allowOvernightChargingTopUp)
        }
    }

    private func pushOutboundMutations(
        session: SyncClientSession,
        peer: inout SyncPeerRecord,
        upToLocalSeq: Int64
    ) async throws -> Int {
        let changeEntries = try await database.fetchChangeLog(afterSeq: peer.lastOutSeq, limit: 10_000)
        let statChanges = try await database.fetchPlayStatChanges(since: nil)
        let tracksWithPlayDelta = try await database.fetchTracksWithPendingPlayCountDelta()

        var skipDeltaByTrackID: [UUID: Int] = [:]
        var statChangeIDs: [UUID] = []
        var referencedTrackIDs = Set<UUID>()
        for ev in statChanges {
            statChangeIDs.append(ev.id)
            if ev.skipCountDelta > 0 {
                skipDeltaByTrackID[ev.trackID, default: 0] += ev.skipCountDelta
                referencedTrackIDs.insert(ev.trackID)
            }
        }
        for entry in changeEntries where entry.entityType == .track {
            if let trackID = UUID(uuidString: entry.entityID) {
                referencedTrackIDs.insert(trackID)
            }
        }

        // Targeted lookup instead of loading all 50,000 tracks on incremental delta sync (E-P1-3).
        var tracksByID: [UUID: Track] = [:]
        tracksByID.reserveCapacity(tracksWithPlayDelta.count + referencedTrackIDs.count)
        for track in tracksWithPlayDelta {
            tracksByID[track.id] = track
        }
        let missingReferencedIDs = referencedTrackIDs.filter { tracksByID[$0] == nil }
        if !missingReferencedIDs.isEmpty {
            let fetched = try await database.fetchTracks(ids: Array(missingReferencedIDs))
            for track in fetched {
                tracksByID[track.id] = track
            }
        }

        // 1. Play & skip count deltas
        var playDeltas: [SyncPlayCountDelta] = []
        var pushedBaselineByTrackID: [UUID: Int] = [:]
        var playCandidateIDs = Set(tracksWithPlayDelta.map(\.id))
        playCandidateIDs.formUnion(skipDeltaByTrackID.keys)
        for trackID in playCandidateIDs {
            guard let track = tracksByID[trackID] else { continue }
            let pDelta = SyncMergeEngine.pendingPlayCountDelta(for: track)
            let sDelta = skipDeltaByTrackID[track.id] ?? 0
            if pDelta > 0 || sDelta > 0 {
                playDeltas.append(SyncPlayCountDelta(
                    trackID: track.id,
                    playCountDelta: pDelta,
                    skipCountDelta: sDelta,
                    lastPlayed: track.lastPlayed
                ))
                pushedBaselineByTrackID[track.id] = track.playCount
            }
        }

        // 2. Ratings, loved, and tag edits recorded since lastOutSeq
        var ratingTrackIDs = Set<UUID>()
        var lovedTrackIDs = Set<UUID>()
        var tagEditTrackIDs = Set<UUID>()
        var changedPlaylistIDs = Set<UUID>()

        for entry in changeEntries where entry.originDeviceID == "local" || entry.originDeviceID == localPeerID {
            switch entry.entityType {
            case .track:
                guard let id = UUID(uuidString: entry.entityID) else { continue }
                switch entry.op {
                case .rating:
                    ratingTrackIDs.insert(id)
                case .loved:
                    lovedTrackIDs.insert(id)
                case .tagEdit:
                    tagEditTrackIDs.insert(id)
                case .upsert:
                    if let t = tracksByID[id] {
                        if t.ratingUpdatedAt != nil && (peer.lastSyncAt == nil || (t.ratingUpdatedAt ?? .distantPast) >= (peer.lastSyncAt ?? .distantPast)) {
                            ratingTrackIDs.insert(id)
                        }
                        if t.lovedUpdatedAt != nil && (peer.lastSyncAt == nil || (t.lovedUpdatedAt ?? .distantPast) >= (peer.lastSyncAt ?? .distantPast)) {
                            lovedTrackIDs.insert(id)
                        }
                        if !t.userEditedFields.isEmpty && t.tagsUpdatedAt != nil {
                            tagEditTrackIDs.insert(id)
                        }
                    }
                default:
                    break
                }
            case .manualPlaylist:
                if let id = UUID(uuidString: entry.entityID), entry.op != .delete {
                    changedPlaylistIDs.insert(id)
                }
            default:
                break
            }
        }

        let ratingUpdates: [SyncRatingUpdate] = ratingTrackIDs.compactMap { id in
            guard let t = tracksByID[id], let updatedAt = t.ratingUpdatedAt else { return nil }
            return SyncRatingUpdate(
                trackID: id,
                rating: t.rating,
                updatedAt: updatedAt,
                originDeviceID: localPeerID
            )
        }

        let lovedUpdates: [SyncLovedUpdate] = lovedTrackIDs.compactMap { id in
            guard let t = tracksByID[id], let updatedAt = t.lovedUpdatedAt else { return nil }
            return SyncLovedUpdate(
                trackID: id,
                isLoved: t.isLoved,
                updatedAt: updatedAt,
                originDeviceID: localPeerID
            )
        }

        let tagEdits: [SyncTrackTagEdit] = tagEditTrackIDs.compactMap { id in
            guard let t = tracksByID[id], !t.userEditedFields.isEmpty else { return nil }
            return SyncTrackTagEdit(
                trackID: id,
                userEditedFields: t.userEditedFields,
                updatedAt: t.tagsUpdatedAt ?? t.dateModified,
                originDeviceID: localPeerID,
                title: t.title,
                artists: t.artists,
                album: t.album,
                albumArtists: t.albumArtists,
                genres: t.genres,
                composers: t.composers,
                year: t.year,
                trackNumber: t.trackNumber,
                trackTotal: t.trackTotal,
                discNumber: t.discNumber,
                discTotal: t.discTotal,
                comment: t.comment,
                grouping: t.grouping,
                lyricsPlain: t.lyricsPlain,
                lyricsSyncedLRC: t.lyricsSyncedLRC,
                isCompilation: t.isCompilation,
                customFields: t.customFields
            )
        }

        var playlistSnapshots: [SyncPlaylistSnapshot] = []
        for pid in changedPlaylistIDs {
            if let playlist = try await database.fetchManualPlaylist(id: pid) {
                let snapshot = buildUpdatedPlaylistSnapshot(for: playlist)
                persistedState.playlistSnapshots[pid] = snapshot
                playlistSnapshots.append(snapshot)
            }
        }

        var meta = persistedState.peerMetadata[peer.peerID] ?? MobilePeerSyncMetadata()
        let outboundStudio: SyncedStudioCustomisation? = await {
            let candidate: SyncedStudioCustomisation?
            if let provider = studioCustomisationProvider {
                candidate = await provider()
            } else {
                candidate = loadLocalStudioCustomisation()
            }
            guard let candidate else { return nil }
            let lastSynced = meta.lastSyncedStudioAppearanceAt
            if let lastSynced, candidate.updatedAt <= lastSynced {
                return nil
            }
            return candidate
        }()

        let totalMutations = playDeltas.count + ratingUpdates.count + lovedUpdates.count + playlistSnapshots.count + tagEdits.count + (outboundStudio == nil ? 0 : 1)
        guard totalMutations > 0 else {
            peer.lastOutSeq = max(peer.lastOutSeq, upToLocalSeq)
            return 0
        }

        // Persist a stable batchID before sending so retries after drop never double-count plays.
        let batchID = meta.pendingOutboundBatchID ?? UUID()
        meta.pendingOutboundBatchID = batchID
        persistedState.peerMetadata[peer.peerID] = meta
        savePersistedState()

        let push = SyncMutationPushMessage(
            batchID: batchID,
            originDeviceID: localPeerID,
            playDeltas: playDeltas,
            ratingUpdates: ratingUpdates,
            lovedUpdates: lovedUpdates,
            playlistSnapshots: playlistSnapshots,
            tagEdits: tagEdits,
            studioCustomisation: outboundStudio
        )

        let ack = try await session.pushMutations(push)

        // Advance baselines & clear pending batchID only after Mac acknowledges.
        for (trackID, baseline) in pushedBaselineByTrackID {
            try await database.updatePlayCountSyncedBaseline(trackID: trackID, baseline: baseline)
        }
        if !statChangeIDs.isEmpty {
            try await database.clearPlayStatChanges(ids: statChangeIDs)
        }
        meta.pendingOutboundBatchID = nil
        if let outboundStudio {
            meta.lastSyncedStudioAppearanceAt = outboundStudio.updatedAt
        }
        persistedState.peerMetadata[peer.peerID] = meta
        savePersistedState()

        peer.lastOutSeq = max(peer.lastOutSeq, upToLocalSeq)
        return ack.alreadyApplied ? 0 : max(ack.appliedCount, totalMutations)
    }

    private struct RemotePullOutcome {
        let entriesCount: Int
        let latestServerSeq: Int64
        let metadataUpdatedCount: Int
        let tracksNeedingAudioOrCommit: [Track]
        let newlyQueuedDeletionCount: Int
    }

    private func pullRemoteChanges(
        session: SyncClientSession,
        peer: inout SyncPeerRecord
    ) async throws -> RemotePullOutcome {
        var cursor = peer.lastInSeq
        var highestSeq = peer.lastInSeq
        var allEntries: [ChangeLogEntry] = []
        var remoteTracksByID: [UUID: Track] = [:]
        var remoteManualPlaylistsByID: [UUID: ManualPlaylist] = [:]
        var remoteSmartPlaylistsByID: [UUID: SmartPlaylist] = [:]
        var latestRemoteStudio: SyncedStudioCustomisation?

        while true {
            try Task.checkCancellation()
            let resp = try await session.fetchChangeLog(afterSeq: cursor, limit: 2000)
            allEntries.append(contentsOf: resp.entries)
            if let studio = resp.studioCustomisation {
                if let existing = latestRemoteStudio {
                    if studio.updatedAt >= existing.updatedAt {
                        latestRemoteStudio = studio
                    }
                } else {
                    latestRemoteStudio = studio
                }
            }
            for track in resp.tracks {
                remoteTracksByID[track.id] = track
            }
            for mp in resp.manualPlaylists {
                remoteManualPlaylistsByID[mp.id] = mp
            }
            for sp in resp.smartPlaylists {
                remoteSmartPlaylistsByID[sp.id] = sp
            }

            highestSeq = max(highestSeq, resp.latestSeq)
            let nextCursor = max(resp.entries.last?.seq ?? cursor, resp.latestSeq)
            if !resp.hasMore || nextCursor <= cursor {
                break
            }
            cursor = nextCursor
        }

        // Targeted lookup of only affected track IDs instead of loading all 50,000 tracks (E-P1-3).
        var targetIDs = Set(remoteTracksByID.keys)
        for entry in allEntries where entry.entityType == .track {
            if let trackID = UUID(uuidString: entry.entityID) {
                targetIDs.insert(trackID)
            }
        }
        let localTracks = targetIDs.isEmpty ? [] : try await database.fetchTracks(ids: Array(targetIDs))
        var localTracksByID: [UUID: Track] = [:]
        localTracksByID.reserveCapacity(localTracks.count)
        for t in localTracks { localTracksByID[t.id] = t }
        let fm = FileManager.default

        var metadataUpdatesToUpsert: [Track] = []
        var tracksNeedingTransfer: [Track] = []
        var deletedCandidateIDs = Set<UUID>()

        // If any track previously marked for removal returned to Mac scope, unqueue its deletion prompt.
        let presentRemoteIDs = Set(remoteTracksByID.keys)
        if !presentRemoteIDs.isEmpty && pendingDeletions.contains(where: { presentRemoteIDs.contains($0.trackID) }) {
            pendingDeletions.removeAll { presentRemoteIDs.contains($0.trackID) }
            persistedState.pendingDeletions = pendingDeletions
            savePersistedState()
        }

        // 1. Reconcile full track records returned by Mac.
        for remoteTrack in remoteTracksByID.values {
            guard SupportedMobileFormats.isSupported(format: remoteTrack.format) else {
                tracksNeedingTransfer.append(remoteTrack) // Tracked as skipped unsupported in plan
                continue
            }

            if let local = localTracksByID[remoteTrack.id] {
                let merged = mergeRemoteTrackIntoLocal(local: local, remote: remoteTrack, remoteOrigin: peer.peerID)
                let remoteSHA = (remoteTrack.contentSHA256?.isEmpty == false ? remoteTrack.contentSHA256 : remoteTrack.fileHash)
                let localSHA = (local.contentSHA256?.isEmpty == false ? local.contentSHA256 : local.fileHash)
                let audioAlreadyMatches = (remoteSHA != nil && remoteSHA == localSHA)
                    && !local.filePath.isEmpty
                    && fm.fileExists(atPath: local.filePath)

                if audioAlreadyMatches {
                    // Tag/rating/loved/play-only change: update metadata in DB, NEVER re-download audio!
                    metadataUpdatesToUpsert.append(merged)
                    localTracksByID[merged.id] = merged
                } else {
                    tracksNeedingTransfer.append(merged)
                }
            } else {
                tracksNeedingTransfer.append(remoteTrack)
            }
        }

        // 2. Apply compact change_log entries (e.g., 1 rating change in 50k tracks, or deletions).
        for entry in allEntries where entry.entityType == .track {
            guard let trackID = UUID(uuidString: entry.entityID) else { continue }
            switch entry.op {
            case .delete:
                if localTracksByID[trackID] != nil {
                    deletedCandidateIDs.insert(trackID)
                }

            case .rating:
                guard remoteTracksByID[trackID] == nil, var local = localTracksByID[trackID] else { continue }
                if let payload = decodeSimplePayload(entry.payloadJSON),
                   let rating = payload.rating {
                    let updatedAt = payload.updatedAt ?? entry.updatedAt
                    let merged = SyncMergeEngine.mergeRating(
                        localRating: local.rating,
                        localUpdatedAt: local.ratingUpdatedAt,
                        localOriginDeviceID: localPeerID,
                        incoming: SyncRatingUpdate(
                            trackID: trackID,
                            rating: rating,
                            updatedAt: updatedAt,
                            originDeviceID: entry.originDeviceID
                        )
                    )
                    if merged.didChange {
                        local.rating = merged.rating
                        local.ratingUpdatedAt = merged.updatedAt
                        localTracksByID[trackID] = local
                        metadataUpdatesToUpsert.append(local)
                    }
                }

            case .loved:
                guard remoteTracksByID[trackID] == nil, var local = localTracksByID[trackID] else { continue }
                if let payload = decodeSimplePayload(entry.payloadJSON),
                   let isLoved = payload.isLoved {
                    let updatedAt = payload.updatedAt ?? entry.updatedAt
                    let merged = SyncMergeEngine.mergeLoved(
                        localIsLoved: local.isLoved,
                        localUpdatedAt: local.lovedUpdatedAt,
                        localOriginDeviceID: localPeerID,
                        incoming: SyncLovedUpdate(
                            trackID: trackID,
                            isLoved: isLoved,
                            updatedAt: updatedAt,
                            originDeviceID: entry.originDeviceID
                        )
                    )
                    if merged.didChange {
                        local.isLoved = merged.isLoved
                        local.lovedUpdatedAt = merged.updatedAt
                        localTracksByID[trackID] = local
                        metadataUpdatesToUpsert.append(local)
                    }
                }

            default:
                break
            }
        }

        // Batch upsert metadata-only updates cleanly.
        if !metadataUpdatesToUpsert.isEmpty {
            var uniqueByID: [UUID: Track] = [:]
            for t in metadataUpdatesToUpsert { uniqueByID[t.id] = t }
            try await database.upsertTracks(Array(uniqueByID.values))
        }

        // 3. Evaluate deletions strictly under zero-silent-delete rules.
        var newlyQueuedCount = 0
        if !deletedCandidateIDs.isEmpty {
            let localIDs = Set(localTracksByID.keys)
            let remotePresent = localIDs.subtracting(deletedCandidateIDs)
            let decision = SyncMergeEngine.evaluateDeletions(
                localTrackIDs: localIDs,
                remotePresentTrackIDs: remotePresent,
                explicitlyConsentedDeletions: []
            )

            let existingPendingIDs = Set(pendingDeletions.map(\.trackID))
            for protectedID in decision.protectedFromSilentDelete where !existingPendingIDs.contains(protectedID) {
                guard let track = localTracksByID[protectedID] else { continue }
                pendingDeletions.append(MobilePendingDeletion(
                    trackID: track.id,
                    title: track.displayTitle,
                    artist: track.artistDisplay,
                    album: track.album,
                    fileSizeBytes: track.fileSize,
                    reason: "Removed from Mac sync scope"
                ))
                newlyQueuedCount += 1
            }
            if newlyQueuedCount > 0 {
                persistedState.pendingDeletions = pendingDeletions
                savePersistedState()
            }
        }

        // 4. Merge manual playlists via SyncMergeEngine.mergePlaylist.
        for remotePlaylist in remoteManualPlaylistsByID.values {
            let remoteSnapshot = makeSnapshot(from: remotePlaylist, originDeviceID: peer.peerID)
            if let localPlaylist = try await database.fetchManualPlaylist(id: remotePlaylist.id) {
                let localSnapshot = buildUpdatedPlaylistSnapshot(for: localPlaylist)
                let mergedSnapshot = SyncMergeEngine.mergePlaylist(local: localSnapshot, remote: remoteSnapshot)
                persistedState.playlistSnapshots[remotePlaylist.id] = mergedSnapshot
                let mergedManual = mergedSnapshot.toManualPlaylist(dateCreated: localPlaylist.dateCreated)
                try await database.upsertManualPlaylist(mergedManual)
            } else {
                persistedState.playlistSnapshots[remotePlaylist.id] = remoteSnapshot
                try await database.upsertManualPlaylist(remotePlaylist)
            }
        }

        // 5. Upsert smart playlists (LWW by dateModified).
        for remoteSmart in remoteSmartPlaylistsByID.values {
            if let localSmart = try await database.fetchSmartPlaylist(id: remoteSmart.id) {
                if remoteSmart.dateModified >= localSmart.dateModified {
                    try await database.upsertSmartPlaylist(remoteSmart)
                }
            } else {
                try await database.upsertSmartPlaylist(remoteSmart)
            }
        }

        // 6. Apply incoming Mac Studio Customisation if newer than local iOS/iPadOS edits.
        if let remoteStudio = latestRemoteStudio {
            await applyIncomingStudioCustomisation(remoteStudio, peerID: peer.peerID)
        }

        return RemotePullOutcome(
            entriesCount: allEntries.count,
            latestServerSeq: highestSeq,
            metadataUpdatedCount: metadataUpdatesToUpsert.count,
            tracksNeedingAudioOrCommit: tracksNeedingTransfer,
            newlyQueuedDeletionCount: newlyQueuedCount
        )
    }

    // MARK: - Cross-Device Studio Customisation Sync (`mobile.studio.preferences.v1`)

    private static let studioPreferencesDefaultsKey = "mobile.studio.preferences.v1"

    private func loadLocalStudioCustomisation() -> SyncedStudioCustomisation? {
        guard let data = studioDefaults.data(forKey: Self.studioPreferencesDefaultsKey),
              let decoded = try? JSONDecoder().decode(MobileStudioSettings.self, from: data) else {
            return nil
        }
        let resolvedUpdatedAt = decoded.updatedAt
            ?? decoded.savedProfiles.map(\.updatedAt).max()
            ?? decoded.deletedProfileTombstones.values.max()
        guard let updatedAt = resolvedUpdatedAt else {
            return nil
        }
        return SyncedStudioCustomisation(
            appearance: decoded.look,
            updatedAt: updatedAt,
            originDeviceID: localPeerID,
            activeProfileID: decoded.activeProfileID,
            profiles: decoded.savedProfiles.isEmpty ? nil : decoded.savedProfiles,
            deletedProfileTombstones: decoded.deletedProfileTombstones.isEmpty ? nil : decoded.deletedProfileTombstones,
            artworkFrame: decoded.artworkFrame,
            widgetSkin: decoded.widgetSkin
        )
    }

    private func applyIncomingStudioCustomisation(_ incoming: SyncedStudioCustomisation, peerID: String) async {
        if let customHandler = onStudioCustomisationReceived {
            await customHandler(incoming)
            var meta = persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
            meta.lastSyncedStudioAppearanceAt = incoming.updatedAt
            persistedState.peerMetadata[peerID] = meta
            savePersistedState()
            return
        }

        var current: MobileStudioSettings
        if let data = studioDefaults.data(forKey: Self.studioPreferencesDefaultsKey),
           let decoded = try? JSONDecoder().decode(MobileStudioSettings.self, from: data) {
            current = decoded
        } else {
            current = MobileStudioSettings()
        }

        // Preserve local accessibility preferences unconditionally across sync.
        let preservedOLED = current.oledPureBlackAccessibility
        var didChange = false

        let incomingProfiles = incoming.profiles ?? []
        let incomingTombstones = incoming.deletedProfileTombstones ?? [:]
        if !incomingProfiles.isEmpty || !incomingTombstones.isEmpty {
            let merged = StudioProfileDocument.mergeProfiles(
                local: current.savedProfiles,
                incoming: incomingProfiles,
                localTombstones: current.deletedProfileTombstones,
                incomingTombstones: incomingTombstones
            )
            if merged.profiles != current.savedProfiles
                || merged.tombstones != current.deletedProfileTombstones {
                current.savedProfiles = merged.profiles
                current.deletedProfileTombstones = merged.tombstones
                didChange = true
            }
        }
        if let existingActive = current.activeProfileID,
           !current.savedProfiles.contains(where: { $0.id == existingActive }) {
            current.activeProfileID = nil
            didChange = true
        }

        if SyncedStudioCustomisation.shouldApply(
            incoming: incoming,
            localUpdatedAt: current.updatedAt,
            localOriginDeviceID: localPeerID
        ) {
            current.look = incoming.appearance
            current.updatedAt = incoming.updatedAt
            // Apply shared cosmetic defaults FIRST so device-specific overrides win (matching applyProfile).
            if let frame = incoming.artworkFrame {
                current.artworkFrame = frame
            }
            if let widgetSkin = incoming.widgetSkin {
                current.widgetSkin = widgetSkin
                if !widgetSkin.isStudioPass {
                    current.lastFreeWidgetSkin = widgetSkin
                }
            }
            if let activeProfileID = incoming.activeProfileID,
               let matched = current.savedProfiles.first(where: { $0.id == activeProfileID }) {
                current.activeProfileID = activeProfileID
                #if canImport(UIKit)
                let isPad = UIDevice.current.userInterfaceIdiom == .pad
                #else
                let isPad = false
                #endif
                let override = isPad ? matched.iPadOverride : matched.iPhoneOverride
                if let skin = override?.mobilePlayerSkin {
                    current.playerSkin = skin
                    current.listening.mobileStage = skin.mappedLegacyStage
                    if !skin.isStudioPass {
                        current.lastFreePlayerSkin = skin
                    }
                }
                if let frame = override?.artworkFrame {
                    current.artworkFrame = frame
                }
                if let widgetSkin = override?.widgetSkin {
                    current.widgetSkin = widgetSkin
                    if !widgetSkin.isStudioPass {
                        current.lastFreeWidgetSkin = widgetSkin
                    }
                }
                if let seekbar = override?.seekbarStyle {
                    current.timeline = seekbar
                }
                if let shelf = override?.shelfStyle {
                    current.shelf = shelf
                }
            } else {
                current.activeProfileID = nil
            }
            didChange = true
        }

        guard didChange else { return }
        current.oledPureBlackAccessibility = preservedOLED

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let encoded = try? encoder.encode(current) {
            studioDefaults.set(encoded, forKey: Self.studioPreferencesDefaultsKey)
        }
        let groupDefaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        let isEntitled: Bool = {
            guard let data = groupDefaults?.data(forKey: "audio.sonokeep.mobile.supporterEntitlement.v1"),
                  let ent = try? JSONDecoder().decode(SupporterEntitlement.self, from: data) else {
                return false
            }
            return ent.isSupporter
        }()
        let effectiveWidgetSkin = isEntitled ? current.widgetSkin : current.free.widgetSkin
        let freeWidgetFallback = current.lastFreeWidgetSkin.isStudioPass ? .standard : current.lastFreeWidgetSkin
        groupDefaults?.set(effectiveWidgetSkin.rawValue, forKey: WidgetNowPlayingSnapshot.widgetSkinDefaultsKey)
        groupDefaults?.set(freeWidgetFallback.rawValue, forKey: WidgetNowPlayingSnapshot.lastFreeWidgetSkinDefaultsKey)
        var meta = persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
        meta.lastSyncedStudioAppearanceAt = incoming.updatedAt
        persistedState.peerMetadata[peerID] = meta
        savePersistedState()
    }

    private func mergeRemoteTrackIntoLocal(local: Track, remote: Track, remoteOrigin: String) -> Track {
        var merged = local

        // Rating LWW
        if let remoteRatingAt = remote.ratingUpdatedAt {
            let ratingMerge = SyncMergeEngine.mergeRating(
                localRating: local.rating,
                localUpdatedAt: local.ratingUpdatedAt,
                localOriginDeviceID: localPeerID,
                incoming: SyncRatingUpdate(
                    trackID: remote.id,
                    rating: remote.rating,
                    updatedAt: remoteRatingAt,
                    originDeviceID: remoteOrigin
                )
            )
            merged.rating = ratingMerge.rating
            merged.ratingUpdatedAt = ratingMerge.updatedAt
        } else if local.ratingUpdatedAt == nil {
            merged.rating = remote.rating
        }

        // Loved LWW
        if let remoteLovedAt = remote.lovedUpdatedAt {
            let lovedMerge = SyncMergeEngine.mergeLoved(
                localIsLoved: local.isLoved,
                localUpdatedAt: local.lovedUpdatedAt,
                localOriginDeviceID: localPeerID,
                incoming: SyncLovedUpdate(
                    trackID: remote.id,
                    isLoved: remote.isLoved,
                    updatedAt: remoteLovedAt,
                    originDeviceID: remoteOrigin
                )
            )
            merged.isLoved = lovedMerge.isLoved
            merged.lovedUpdatedAt = lovedMerge.updatedAt
        } else if local.lovedUpdatedAt == nil {
            merged.isLoved = remote.isLoved
        }

        // Play count delta reconciliation (preserve any un-pushed local plays)
        let pendingLocalPlays = SyncMergeEngine.pendingPlayCountDelta(for: local)
        let remoteIncrease = max(0, remote.playCount - local.playCountSyncedBaseline)
        if remoteIncrease > 0 {
            merged.playCount = max(remote.playCount, local.playCountSyncedBaseline + remoteIncrease) + pendingLocalPlays
            merged.playCountSyncedBaseline = local.playCountSyncedBaseline + remoteIncrease
        }
        if let remoteLast = remote.lastPlayed {
            if let localLast = local.lastPlayed {
                merged.lastPlayed = max(localLast, remoteLast)
            } else {
                merged.lastPlayed = remoteLast
            }
        }

        // Tag metadata LWW (keeping local filePath & mobile audio copy properties intact)
        let remoteTagTime = remote.tagsUpdatedAt ?? remote.dateModified
        let localTagTime = local.tagsUpdatedAt
        let shouldTakeRemoteTags = local.userEditedFields.isEmpty
            || (localTagTime == nil)
            || remoteTagTime > (localTagTime ?? .distantPast)
            || (remoteTagTime == localTagTime && remoteOrigin > localPeerID)

        if shouldTakeRemoteTags {
            merged.title = remote.title
            merged.artists = remote.artists
            merged.album = remote.album
            merged.albumArtists = remote.albumArtists
            merged.genres = remote.genres
            merged.composers = remote.composers
            merged.year = remote.year
            merged.originalYear = remote.originalYear
            merged.releaseDate = remote.releaseDate
            merged.trackNumber = remote.trackNumber
            merged.trackTotal = remote.trackTotal
            merged.discNumber = remote.discNumber
            merged.discTotal = remote.discTotal
            merged.comment = remote.comment
            merged.grouping = remote.grouping
            merged.lyricsPlain = remote.lyricsPlain
            merged.lyricsSyncedLRC = remote.lyricsSyncedLRC
            merged.isCompilation = remote.isCompilation
            merged.isGapless = remote.isGapless
            merged.artworkHash = remote.artworkHash
            merged.artworkWidth = remote.artworkWidth
            merged.artworkHeight = remote.artworkHeight
            merged.hasFrontCover = remote.hasFrontCover
            merged.customFields = remote.customFields
            merged.albumType = remote.albumType
            merged.albumReleaseType = remote.albumReleaseType
            merged.replayGainTrackDb = remote.replayGainTrackDb ?? local.replayGainTrackDb
            merged.replayGainTrackPeak = remote.replayGainTrackPeak ?? local.replayGainTrackPeak
            merged.replayGainAlbumDb = remote.replayGainAlbumDb ?? local.replayGainAlbumDb
            merged.replayGainAlbumPeak = remote.replayGainAlbumPeak ?? local.replayGainAlbumPeak
            merged.tagsUpdatedAt = remote.tagsUpdatedAt ?? local.tagsUpdatedAt
            merged.dateModified = max(local.dateModified, remote.dateModified)
            merged.userEditedFields = []
        }

        if let remoteSHA = remote.contentSHA256, !remoteSHA.isEmpty {
            merged.contentSHA256 = remoteSHA
        }

        return merged
    }

    private func buildUpdatedPlaylistSnapshot(for playlist: ManualPlaylist) -> SyncPlaylistSnapshot {
        let now = playlist.dateModified
        let previous = persistedState.playlistSnapshots[playlist.id]
        var remainingPreviousByTrack: [UUID: [SyncPlaylistEntry]] = [:]
        if let previous {
            for entry in previous.entries where !entry.isDeleted {
                remainingPreviousByTrack[entry.trackID, default: []].append(entry)
            }
        }

        var nextEntries: [SyncPlaylistEntry] = []
        var keptEntryIDs = Set<UUID>()
        for (idx, trackID) in playlist.trackIDs.enumerated() {
            let orderKey = Double(idx + 1) * 1000.0
            if var list = remainingPreviousByTrack[trackID], !list.isEmpty {
                var reused = list.removeFirst()
                remainingPreviousByTrack[trackID] = list
                if reused.orderKey != orderKey {
                    reused.orderKey = orderKey
                    reused.updatedAt = max(reused.updatedAt, now)
                    reused.originDeviceID = localPeerID
                }
                keptEntryIDs.insert(reused.entryID)
                nextEntries.append(reused)
            } else {
                let fresh = SyncPlaylistEntry(
                    entryID: UUID(),
                    trackID: trackID,
                    orderKey: orderKey,
                    addedAt: now,
                    updatedAt: now,
                    deletedAt: nil,
                    originDeviceID: localPeerID
                )
                keptEntryIDs.insert(fresh.entryID)
                nextEntries.append(fresh)
            }
        }

        // Preserve tombstones for removed entries so concurrent merges honor deletions cleanly.
        if let previous {
            for oldEntry in previous.entries where !keptEntryIDs.contains(oldEntry.entryID) {
                var tomb = oldEntry
                if !tomb.isDeleted {
                    tomb.deletedAt = max(now, SyncMergeEngine.nextMonotonicTimestamp(after: tomb.updatedAt, now: now))
                    tomb.originDeviceID = localPeerID
                }
                nextEntries.append(tomb)
            }
        }

        return SyncPlaylistSnapshot(
            playlistID: playlist.id,
            name: playlist.name,
            description: playlist.description,
            metadataUpdatedAt: now,
            originDeviceID: localPeerID,
            entries: nextEntries
        )
    }

    private func makeSnapshot(from playlist: ManualPlaylist, originDeviceID: String) -> SyncPlaylistSnapshot {
        let entries = playlist.trackIDs.enumerated().map { idx, trackID in
            SyncPlaylistEntry(
                entryID: Self.deterministicEntryID(playlistID: playlist.id, trackID: trackID, occurrence: idx),
                trackID: trackID,
                orderKey: Double(idx + 1) * 1000.0,
                addedAt: playlist.dateCreated,
                updatedAt: playlist.dateModified,
                deletedAt: nil,
                originDeviceID: originDeviceID
            )
        }
        return SyncPlaylistSnapshot(
            playlistID: playlist.id,
            name: playlist.name,
            description: playlist.description,
            metadataUpdatedAt: playlist.dateModified,
            originDeviceID: originDeviceID,
            entries: entries
        )
    }

    private static func deterministicEntryID(playlistID: UUID, trackID: UUID, occurrence: Int) -> UUID {
        let seed = "\(playlistID.uuidString)|\(trackID.uuidString)|\(occurrence)"
        let hex = SyncSHA256.hashData(Data(seed.utf8))
        let chars = Array(hex.prefix(32))
        let formatted = "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
        return UUID(uuidString: formatted) ?? UUID()
    }

    // MARK: - Helpers

    private func configureBrowserCallbacks() {
        peerBrowser.onPeersChanged = { [weak self] peers in
            Task { @MainActor [weak self] in
                self?.handleDiscoveredMacsUpdate(peers)
            }
        }
    }

    private func registerLifecycleObservers() {
        #if canImport(UIKit)
        let bgToken = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidEnterBackground()
            }
        }
        let fgToken = notificationCenter.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidBecomeActive()
            }
        }
        lifecycleTokens.append(contentsOf: [bgToken, fgToken])
        #endif
    }

    private func registerBackgroundTaskHandlers() {
        backgroundTasks.registerSystemHandlers(
            onContinuedTask: { [weak self] handle in
                self?.handleContinuedTaskLaunched(handle)
            },
            onOvernightTopUp: { [weak self] in
                guard let self else { return false }
                guard self.scope.allowOvernightChargingTopUp, !self.pairedPeers.isEmpty else { return true }
                await self.syncNow()
                await self.backgroundTasks.updateOvernightTopUpSchedule(enabled: self.scope.allowOvernightChargingTopUp)
                if case .idle = self.phase {
                    return true
                }
                return false
            },
            onExpiration: { [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
        )
    }

    private func loadPersistedPeersAndCatalog() async {
        try? await reloadPairedPeers()
        // Defer refreshScopeCatalog() until MobileSyncScopeEditorView opens so cold launch
        // never triggers a duplicate 50k-track load + AlbumGrouper pass (E-P0-2).
        if let first = pairedPeers.first {
            await backgroundTasks.updateOvernightTopUpSchedule(enabled: first.scope.allowOvernightChargingTopUp)
        }
    }

    public func reloadPairedPeers() async throws {
        let peers = try await database.fetchSyncPeers()
        pairedPeers = peers
        if let first = peers.first {
            scope = first.scope
            lastSyncDate = peers.compactMap(\.lastSyncAt).max()
        } else {
            lastSyncDate = nil
        }
    }

    private func selectTargetPeerForSync(preferredPeerID: String? = nil) -> SyncPeerRecord? {
        if let preferredPeerID,
           let preferred = pairedPeers.first(where: {
               $0.peerID.caseInsensitiveCompare(preferredPeerID) == .orderedSame
           }) {
            return preferred
        }
        if let cp = activeCheckpoint,
           let match = pairedPeers.first(where: { $0.peerID == cp.peerID }),
           resolveSyncEndpoint(forPeerID: match.peerID) != nil {
            return match
        }
        if let onlinePeer = pairedPeers.first(where: { peer in
            discoveredMacs.contains(where: { $0.peerID == peer.peerID })
        }) {
            return onlinePeer
        }
        if let cachedPeer = pairedPeers.first(where: { cachedEndpointsByPeerID[$0.peerID] != nil }) {
            return cachedPeer
        }
        return pairedPeers.first
    }

    public func isPeerInRange(_ peerID: String) -> Bool {
        discoveredMacs.contains(where: { $0.peerID == peerID })
    }

    private func resolveSyncEndpoint(forPeerID peerID: String) -> NWEndpoint? {
        if let discovered = discoveredMacs.first(where: { $0.peerID == peerID }) {
            return discovered.endpoint
        }
        return cachedEndpointsByPeerID[peerID]
    }

    private func scheduleAutoSyncIfEligible(for macs: [SyncDiscoveredMac]) {
        guard autoSyncEnabled, isAppInForeground else { return }
        guard !isActivelySyncing else { return }
        if case .pairing = phase { return }
        if case .storageFull = phase { return }

        let now = Date()
        guard let matchedPeer = pairedPeers.first(where: { peer in
            guard macs.contains(where: { $0.peerID == peer.peerID }) else { return false }
            if let lastAuto = lastAutoSyncCompletedAtByPeer[peer.peerID],
               now.timeIntervalSince(lastAuto) < autoSyncCooldownSeconds {
                let hasPendingScope = persistedState.peerMetadata[peer.peerID]?.hasUnpushedScopeChange == true
                let hasCheckpoint = activeCheckpoint?.peerID == peer.peerID
                return hasPendingScope || hasCheckpoint
            }
            return true
        }) else {
            return
        }

        autoSyncDebounceTask?.cancel()
        let delayNanos = UInt64(autoSyncDebounceSeconds * 1_000_000_000)
        let targetPeerID = matchedPeer.peerID
        autoSyncDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            guard self.autoSyncEnabled, self.isAppInForeground, !self.isActivelySyncing else { return }
            guard self.resolveSyncEndpoint(forPeerID: targetPeerID) != nil else { return }
            await self.syncNow()
        }
    }

    private func handlePhaseTransition(to newPhase: MobileSyncPhase) {
        updateForegroundKeepAwake()
        notificationCenter.post(name: .sonoKeepMobileSyncStateDidChange, object: nil)
        if case .idle = newPhase {
            backgroundTasks.restoreIdleTimer()
        }
    }

    private func updateForegroundKeepAwake() {
        backgroundTasks.updateIdleTimer(
            isActivelySyncing: isActivelySyncing,
            keepScreenAwake: scope.keepScreenAwakeWhileSyncing,
            isAppInForeground: isAppInForeground
        )
    }

    private static func resolvePairingEndpoint(for mac: SyncDiscoveredMac) -> NWEndpoint {
        if let rawPort = mac.txtRecords["pairPort"] ?? mac.txtRecords["pport"],
           let parsed = UInt16(rawPort),
           let nwPort = NWEndpoint.Port(rawValue: parsed),
           case .hostPort(let host, _) = mac.endpoint {
            return .hostPort(host: host, port: nwPort)
        }
        return mac.endpoint
    }

    private struct CompactChangePayload: Decodable {
        let rating: Int?
        let isLoved: Bool?
        let updatedAt: Double?
    }

    private func decodeSimplePayload(_ json: String) -> (rating: Int?, isLoved: Bool?, updatedAt: Date?)? {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CompactChangePayload.self, from: data) else {
            return nil
        }
        let date = decoded.updatedAt.map { Date(timeIntervalSince1970: $0) }
        return (decoded.rating, decoded.isLoved, date)
    }

    private static func formatUnsupportedSummary(tracks: [Track]) -> String {
        let wmaCount = tracks.filter { $0.format == .wma }.count
        if wmaCount > 0 {
            let noun = wmaCount == 1 ? "WMA file" : "WMA files"
            return "Skipped \(wmaCount) \(noun). \(SupportedMobileFormats.wmaRefusalReason)"
        }
        let count = tracks.count
        let noun = count == 1 ? "file" : "files"
        return "Skipped \(count) unsupported \(noun)."
    }

    private static func loadPersistedState(from url: URL) -> MobilePersistedSyncState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return try? dec.decode(MobilePersistedSyncState.self, from: data)
    }

    private func savePersistedState() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? enc.encode(persistedState) else { return }
        let parent = stateFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try? data.write(to: stateFileURL, options: .atomic)
    }

    private static func defaultDeviceDisplayName() -> String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "iPhone"
        #endif
    }

    private static func defaultDeviceModelIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let mirror = Mirror(reflecting: sysinfo.machine)
        let identifier = mirror.children.reduce(into: "") { partial, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            partial.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "iPhone" : identifier
    }
}
