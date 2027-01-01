import Combine
import Foundation
import Network
import SwiftUI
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
        reason: String = String(localized: "No longer selected for this device"),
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
    public let sidecarSyncWarning: String?
    /// Songs the Mac could not send this time. They are tried again on the next sync.
    public let failedTrackCount: Int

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
        latestOutSeq: Int64,
        sidecarSyncWarning: String? = nil,
        failedTrackCount: Int = 0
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
        self.sidecarSyncWarning = sidecarSyncWarning
        self.failedTrackCount = failedTrackCount
    }
}

/// Errors surfaced by `MobileSyncManager`.
public enum MobileSyncClientError: Error, LocalizedError, Sendable, Equatable {
    case invalidSixDigitCode
    case noPairedMac
    case pairedMacNotInRange(String)
    case peerNotFound(String)
    case codeNotAccepted
    case macShowsNoCode
    case macForgotThisDevice(String)
    case localNetworkOff

    public var errorDescription: String? {
        switch self {
        case .invalidSixDigitCode:
            return String(localized: "Enter the 6-digit code shown on your Mac.")
        case .noPairedMac:
            return String(localized: "Pair with your Mac before syncing.")
        case .pairedMacNotInRange(let name):
            return String(localized: "\(name) is not in range. Open SonoKeep on your Mac on the same Wi-Fi network.")
        case .peerNotFound:
            return String(localized: "This Mac is no longer paired. Pair it again with a new code.")
        case .codeNotAccepted:
            return String(localized: "Your Mac didn’t accept this code. Check the 6 digits, or show a new code on your Mac.")
        case .macShowsNoCode:
            return String(localized: "Your Mac isn’t showing a pairing code. In SonoKeep on your Mac, open Devices and choose Pair iPhone or iPad.")
        case .macForgotThisDevice(let name):
            return String(localized: "\(name) no longer knows this device. Pair it again with a new code.")
        case .localNetworkOff:
            return String(localized: "SonoKeep can’t look for your Mac because Local Network is off. Turn it on in Settings.")
        }
    }
}

/// Transparent receipt of what moved in each direction during the most recent completed Mac sync.
public struct MobileLastSyncReceipt: Codable, Sendable, Equatable {
    public let completedAt: Date
    public let peerName: String
    public let pushedPlayDeltas: Int
    public let pushedRatingsAndLoves: Int
    public let pushedTagEdits: Int
    public let pushedPlaylists: Int
    public let pulledAudioTracks: Int
    public let pulledMetadataUpdates: Int
    public let pulledPlaylists: Int
    public let studioSynced: Bool

    public init(
        completedAt: Date,
        peerName: String,
        pushedPlayDeltas: Int,
        pushedRatingsAndLoves: Int,
        pushedTagEdits: Int,
        pushedPlaylists: Int,
        pulledAudioTracks: Int,
        pulledMetadataUpdates: Int,
        pulledPlaylists: Int,
        studioSynced: Bool
    ) {
        self.completedAt = completedAt
        self.peerName = peerName
        self.pushedPlayDeltas = pushedPlayDeltas
        self.pushedRatingsAndLoves = pushedRatingsAndLoves
        self.pushedTagEdits = pushedTagEdits
        self.pushedPlaylists = pushedPlaylists
        self.pulledAudioTracks = pulledAudioTracks
        self.pulledMetadataUpdates = pulledMetadataUpdates
        self.pulledPlaylists = pulledPlaylists
        self.studioSynced = studioSynced
    }

    public var sentSummary: String {
        var parts: [String] = []
        if pushedPlayDeltas > 0 { parts.append(countText(pushedPlayDeltas, "play")) }
        if pushedRatingsAndLoves > 0 { parts.append(countText(pushedRatingsAndLoves, "rating")) }
        if pushedTagEdits > 0 { parts.append(countText(pushedTagEdits, "tag edit")) }
        if pushedPlaylists > 0 { parts.append(countText(pushedPlaylists, "playlist")) }
        if studioSynced { parts.append(String(localized: "Studio look")) }
        return parts.isEmpty ? String(localized: "Up to date") : parts.joined(separator: " · ")
    }

    public var receivedSummary: String {
        var parts: [String] = []
        if pulledAudioTracks > 0 { parts.append(countText(pulledAudioTracks, "song")) }
        if pulledMetadataUpdates > 0 { parts.append(countText(pulledMetadataUpdates, "metadata update")) }
        if pulledPlaylists > 0 { parts.append(countText(pulledPlaylists, "playlist")) }
        if studioSynced { parts.append(String(localized: "Studio look")) }
        return parts.isEmpty ? String(localized: "Up to date") : parts.joined(separator: " · ")
    }
}

// MARK: - Internal Persisted Peer State

private struct MobilePersistedSyncState: Codable, Sendable {
    var localPeerID: String
    var autoSyncEnabled: Bool = true
    var peerMetadata: [String: MobilePeerSyncMetadata] = [:]
    var pendingDeletions: [MobilePendingDeletion] = []
    var playlistSnapshots: [UUID: SyncPlaylistSnapshot] = [:]
    var lastSyncReceipt: MobileLastSyncReceipt? = nil
    /// Optional, because state saved by older versions does not have it.
    var removedMacs: [String: MobileRemovedMac]? = nil
}

/// What a Mac already knows about the plays on this device, kept when it is removed here. If it is paired again, the same
/// plays must not count twice.
private struct MobileRemovedMac: Codable, Sendable {
    var playBaselines: [UUID: Int] = [:]
    var acknowledgedStatChangeIDs: Set<UUID> = []
    /// Batches whose answer never came. The Mac may have counted their plays.
    var pendingPlays: [MobilePendingOutboundBatch] = []
    /// Its songs. What is played of them waits for this Mac and does not count as told because another one heard of it.
    var trackIDs: Set<UUID>? = nil
}

internal struct MobilePendingOutboundBatch: Codable, Sendable {
    let payload: SyncMutationPushMessage
    let pushedBaselineByTrackID: [UUID: Int]
    let statChangeIDs: [UUID]
    let upToOutSeq: Int64
    let studioUpdatedAt: Date?
}

/// Writes the sync state to its file. A big library makes this slow, so most callers use it away from the main
/// thread. An older state never replaces a newer one.
private final class MobileSyncStateWriter: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var writtenRevision = 0

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func write(_ state: MobilePersistedSyncState, revision: Int) {
        guard lock.withLock({ revision > writtenRevision }) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(state) else { return }
        lock.withLock {
            guard revision > writtenRevision else { return }
            let parent = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return }
            writtenRevision = revision
        }
    }
}

/// One change in the log of the Mac, to recognise it again.
struct MacChange: Codable, Sendable, Equatable {
    let number: Int64
    let entityID: String
    let op: String
    let date: Date

    init(_ entry: ChangeLogEntry) {
        number = entry.seq
        entityID = entry.entityID
        op = entry.op.rawValue
        date = entry.updatedAt
    }

    /// The same number for something else: an older backup was restored on the Mac, and it went on counting from there.
    func isContradicted(by entry: ChangeLogEntry) -> Bool {
        guard entry.seq == number else { return false }
        let isSameTime = abs(entry.updatedAt.timeIntervalSince(date)) < 1
        return entry.entityID != entityID || entry.op.rawValue != op || !isSameTime
    }
}

private struct MobilePeerSyncMetadata: Codable, Sendable {
    var scopeUpdatedAt: Date?
    var hasUnpushedScopeChange: Bool = false
    var lastSyncedScope: SyncScopeConfiguration?
    var needsLosslessUpgrade: Bool = false
    /// The scope grew or changed since the last complete sync. The change log only lists edits, so music that was
    /// already on the Mac arrives only with a full pull.
    var needsFullScopePull: Bool = false
    /// `SyncScopeResponseMessage.selection` of the last sync.
    var lastSelection: String?
    var pendingOutboundBatchID: UUID?
    var pendingOutboundBatch: MobilePendingOutboundBatch?
    var pendingOutboundQueue: [MobilePendingOutboundBatch] = []
    var syncedTrackIDs: Set<UUID> = []
    var lastSyncedStudioAppearanceAt: Date?
    /// Songs the Mac could not send last time. The change log does not list them again, so they are kept here.
    var tracksToRetry: [Track] = []
    /// Songs from this Mac that the user deleted on this device. They stay away until the sync selection changes.
    var removedOnDeviceTrackIDs: Set<UUID> = []
    /// The last change that came from this Mac. Its number alone does not say whether the Mac still has the same past.
    var lastChange: MacChange?
    /// Tracks that arrived from this Mac without a file hash; retried via a full pull only when this set changes or at most once a day.
    var missingHashTrackIDs: Set<UUID> = []
    /// When the last full-scope retry pull ran for `missingHashTrackIDs`. Nil means one retry is still due.
    var lastMissingHashFullPullAt: Date?
    /// Per-peer play-count baselines used when multiple Macs are paired so syncing one Mac never wipes
    /// pending play deltas destined for another Mac (and shared tracks never double-count on pull).
    var syncedPlayBaselineByTrackID: [UUID: Int] = [:]
    /// `play_stat_changes` row IDs already acknowledged by this peer while another paired Mac still needs them.
    var acknowledgedStatChangeIDs: Set<UUID> = []
    /// `LibraryDatabase.sidecarMark` here and on the Mac when both had the same notes, plays and queues, and the day on which
    /// they compared all of them.
    var sidecarMarks: [String]?
    /// How far the Mac had counted its changes, also when a sync was cut before those were fetched.
    var latestNumberOnMac: Int64?
    /// Other music was chosen since the last full list from this Mac, so that list shows what may leave this device.
    var looksForUnchosenSongs: Bool?

    init() {}

    private enum CodingKeys: String, CodingKey {
        case scopeUpdatedAt, hasUnpushedScopeChange, lastSyncedScope, needsLosslessUpgrade, needsFullScopePull
        case pendingOutboundBatchID, pendingOutboundBatch, pendingOutboundQueue
        case syncedTrackIDs, lastSyncedStudioAppearanceAt, tracksToRetry, removedOnDeviceTrackIDs, lastChange, lastSelection
        case missingHashTrackIDs, lastMissingHashFullPullAt
        case syncedPlayBaselineByTrackID, acknowledgedStatChangeIDs, sidecarMarks, latestNumberOnMac
        case looksForUnchosenSongs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scopeUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .scopeUpdatedAt)
        hasUnpushedScopeChange = try c.decodeIfPresent(Bool.self, forKey: .hasUnpushedScopeChange) ?? false
        lastSyncedScope = try c.decodeIfPresent(SyncScopeConfiguration.self, forKey: .lastSyncedScope)
        needsLosslessUpgrade = try c.decodeIfPresent(Bool.self, forKey: .needsLosslessUpgrade) ?? false
        // Missing in state saved before this flag existed: pull everything in scope once to be sure.
        needsFullScopePull = try c.decodeIfPresent(Bool.self, forKey: .needsFullScopePull) ?? true
        lastSelection = try c.decodeIfPresent(String.self, forKey: .lastSelection)
        pendingOutboundBatchID = try c.decodeIfPresent(UUID.self, forKey: .pendingOutboundBatchID)
        pendingOutboundBatch = try c.decodeIfPresent(MobilePendingOutboundBatch.self, forKey: .pendingOutboundBatch)
        pendingOutboundQueue = try c.decodeIfPresent([MobilePendingOutboundBatch].self, forKey: .pendingOutboundQueue) ?? []
        syncedTrackIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .syncedTrackIDs) ?? []
        lastSyncedStudioAppearanceAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedStudioAppearanceAt)
        tracksToRetry = (try? c.decodeIfPresent([Track].self, forKey: .tracksToRetry)) ?? []
        removedOnDeviceTrackIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .removedOnDeviceTrackIDs) ?? []
        lastChange = try? c.decodeIfPresent(MacChange.self, forKey: .lastChange)
        missingHashTrackIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .missingHashTrackIDs) ?? []
        lastMissingHashFullPullAt = try c.decodeIfPresent(Date.self, forKey: .lastMissingHashFullPullAt)
        syncedPlayBaselineByTrackID = try c.decodeIfPresent([UUID: Int].self, forKey: .syncedPlayBaselineByTrackID) ?? [:]
        acknowledgedStatChangeIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .acknowledgedStatChangeIDs) ?? []
        sidecarMarks = try? c.decodeIfPresent([String].self, forKey: .sidecarMarks)
        latestNumberOnMac = try? c.decodeIfPresent(Int64.self, forKey: .latestNumberOnMac)
        looksForUnchosenSongs = try? c.decodeIfPresent(Bool.self, forKey: .looksForUnchosenSongs)
    }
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
    /// Local Network is turned off for SonoKeep in Settings, so no Mac can be found.
    @Published public private(set) var isLocalNetworkOff = false
    @Published public private(set) var pairedPeers: [SyncPeerRecord] = []
    @Published public var scope: SyncScopeConfiguration {
        didSet {
            guard scope != oldValue else { return }
            updateForegroundKeepAwake()
        }
    }
    /// Active peer targeted by the scope editor and options UI when multiple Macs are paired.
    @Published public var selectedScopePeerID: String? {
        didSet {
            guard selectedScopePeerID != oldValue else { return }
            if let peerID = selectedScopePeerID,
               let peer = pairedPeers.first(where: { $0.peerID == peerID }) {
                scope = peer.scope
            }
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
    @Published public private(set) var sidecarSyncWarning: String?
    /// Names the songs the Mac could not send in the last sync.
    @Published public private(set) var failedTransferSummary: String?
    @Published public private(set) var estimatedTransferBytes: Int64 = 0
    @Published public private(set) var lastSyncReceipt: MobileLastSyncReceipt?
    @Published public private(set) var matchedTrackCount: Int = 0
    @Published public private(set) var activeCheckpoint: MobileSyncCheckpoint?
    /// The albums without their songs.
    @Published public private(set) var availableAlbumsForScope: [GroupedAlbum] = []
    private var isScopeCatalogInUse = false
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
    private let stateWriter: MobileSyncStateWriter
    private var stateRevision = 0
    private let notificationCenter: NotificationCenter
    private let autoSyncDebounceSeconds: TimeInterval
    private let autoSyncCooldownSeconds: TimeInterval
    private let staleDiscoveryGraceSeconds: TimeInterval

    private var persistedState: MobilePersistedSyncState
    private var cachedEndpointsByPeerID: [String: NWEndpoint] = [:]
    private var prioritizedTrackIDs: [UUID] = []
    /// The sync that is running or, after Stop, still ending. The next one waits for it.
    private var activeSyncTask: Task<Void, Never>?
    private var isStartingSync = false
    /// Stop means stop: automatic sync waits until the app was closed and opened again, or the choice of music changes.
    private var stoppedByUser = false
    /// Tells the player that a song has another file now. `false` while it still uses the old one.
    var playerTakesFile: ((Track) -> Bool)?
    /// The songs the player has in its queue or plays now. Without it, no song is joined with the Mac's.
    var songsOfPlayer: (() -> Set<UUID>)?
    /// Pages that show nearby Macs. The search goes on while one of them is open.
    private var discoveryViewers: Set<UUID> = []
    private var sidecarSyncTailTask: Task<Void, Never>?
    private var activeSession: SyncClientSession?
    private var activeSyncPeerID: String?
    private var isBackgroundExpirationActive = false
    /// A running sync is at the part in which it sends and takes over changes, before the songs arrive.
    private var isExchangingChanges = false
    /// How often a sync that lost its connection was tried again since the last song arrived. `nil`: the Mac has not answered yet.
    private var triesAfterBreak: Int?
    private var isAppInForeground = true
    private var isDiscoveryActive = false
    private var discoverySuspendedInBackground = false
    private var isOvernightDiscoveryActive = false
    private var autoSyncDebounceTask: Task<Void, Never>?
    private var staleDiscoveryGraceTask: Task<Void, Never>?
    var lastAutoSyncCompletedAtByPeer: [String: Date] = [:]
    /// When automatic sync last tried each Mac, whatever came of it.
    var lastAutoSyncStartedAtByPeer: [String: Date] = [:]
    /// The wish each Mac announced when it was last synced with, empty for none. "Sync Now" there announces a new one.
    private var answeredWishes: [String: String] = [:]
    /// The newest choice of music per Mac. A running sync still holds the choice it started with.
    private var chosenScopes: [String: SyncScopeConfiguration] = [:]
    private var lifecycleTokens: [NSObjectProtocol] = []
    private let studioDefaults: UserDefaults
    private let albumNotesStore: LocalAlbumNotesStore?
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
        staleDiscoveryGraceSeconds: TimeInterval = 3.0,
        studioDefaults: UserDefaults = .standard,
        albumNotesStore: LocalAlbumNotesStore? = nil,
        studioCustomisationProvider: (@Sendable () async -> SyncedStudioCustomisation?)? = nil,
        onStudioCustomisationReceived: (@Sendable (SyncedStudioCustomisation) async -> Void)? = nil
    ) {
        self.database = database
        self.pskStore = pskStore
        self.studioDefaults = studioDefaults
        self.albumNotesStore = albumNotesStore
        self.studioCustomisationProvider = studioCustomisationProvider
        self.onStudioCustomisationReceived = onStudioCustomisationReceived
        self.scheduler = scheduler ?? MobileSyncScheduler(
            database: database,
            notificationCenter: notificationCenter
        )
        self.backgroundTasks = backgroundTasks ?? MobileSyncBackgroundTasks()
        self.peerBrowser = peerBrowser
        let stateFileURL = stateDirectoryURL.appendingPathComponent("mobile-sync-state.json")
        self.stateFileURL = stateFileURL
        self.stateWriter = MobileSyncStateWriter(fileURL: stateFileURL)
        self.notificationCenter = notificationCenter
        self.autoSyncDebounceSeconds = max(0.05, autoSyncDebounceSeconds)
        self.autoSyncCooldownSeconds = max(0, autoSyncCooldownSeconds)
        self.staleDiscoveryGraceSeconds = max(0.01, staleDiscoveryGraceSeconds)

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
        self.lastSyncReceipt = state.lastSyncReceipt
        self.activeCheckpoint = self.backgroundTasks.checkpointStore.load()

        if let checkpoint = self.activeCheckpoint, !checkpoint.remainingTrackIDs.isEmpty {
            self.phase = .pausedBackground(remaining: checkpoint.remainingTrackIDs.count)
        }

        savePersistedState()
        configureBrowserCallbacks()

        if observeAppLifecycle {
            self.isAppInForeground = !MobileBackgroundWork.isInBackground()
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
        staleDiscoveryGraceTask?.cancel()
        activeSyncTask?.cancel()
    }

    // MARK: - Discovery & Auto-Sync

    public func startDiscovery() {
        guard isAppInForeground || isOvernightDiscoveryActive else {
            discoverySuspendedInBackground = true
            return
        }
        discoverySuspendedInBackground = false
        isDiscoveryActive = true
        peerBrowser.start()
        if case .idle = phase, discoveredMacs.isEmpty {
            phase = .searching
        }
    }

    /// A page that lists Macs has appeared. Each window has its own number, an iPad can show the page twice.
    func beginDiscovery(for viewer: UUID) {
        discoveryViewers.insert(viewer)
        startDiscovery()
    }

    /// A page that lists Macs has gone. Another page, or automatic sync, may still need the search.
    func endDiscovery(for viewer: UUID) {
        discoveryViewers.remove(viewer)
        guard discoveryViewers.isEmpty, pairedPeers.isEmpty || !autoSyncEnabled else { return }
        stopDiscovery()
    }

    func handleLocalNetworkAccess(denied: Bool) {
        if isLocalNetworkOff != denied { isLocalNetworkOff = denied }
    }

    public func stopDiscovery() {
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        staleDiscoveryGraceTask?.cancel()
        staleDiscoveryGraceTask = nil
        isDiscoveryActive = false
        discoverySuspendedInBackground = false
        peerBrowser.stop()
        discoveredMacs = []
        if case .searching = phase {
            phase = .idle
        }
    }

    /// Injects discovered Macs directly (used by `SyncPeerBrowser` callbacks and unit tests).
    public func handleDiscoveredMacsUpdate(_ macs: [SyncDiscoveredMac]) {
        if macs.isEmpty, staleDiscoveryGraceTask != nil {
            return
        }
        staleDiscoveryGraceTask?.cancel()
        staleDiscoveryGraceTask = nil
        discoveredMacs = macs
        for mac in macs {
            cachedEndpointsByPeerID[mac.peerID] = mac.endpoint
        }

        if case .searching = phase, !macs.isEmpty {
            phase = .idle
        }
        // "… is not in range" is no longer true once this Mac is seen again. Without automatic sync nothing else takes it away.
        if let peer = pairedPeers.first(where: { $0.peerID == lastTriedPeerID }),
           macs.contains(where: { $0.peerID == peer.peerID }),
           phase == .error(MobileSyncClientError.pairedMacNotInRange(peer.displayName).localizedDescription) {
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
        let digits = sixDigitCode.withPlainDigits.filter { $0.isASCII && $0.isNumber }
        guard digits.count == SyncPairingManager.codeLength else {
            throw MobileSyncClientError.invalidSixDigitCode
        }

        // A sync with another Mac goes on while this one is being paired.
        let previousPhase = phase
        if !isActivelySyncing { phase = .pairing }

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
            let known = pairedPeers.first { $0.peerID == result.peerID }
            let initialScope = known?.scope ?? (pairedPeers.isEmpty ? scope : SyncScopeConfiguration())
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

            var meta = persistedState.peerMetadata[result.peerID] ?? MobilePeerSyncMetadata()
            meta.lastChange = nil
            if known != nil {
                // The Mac starts with an empty choice for a newly paired device. The choice made here stays.
                // Keep any pending outbound queue so in-flight batches retain their idempotent batchIDs
                // (Mac preserves appliedBatchIDs on re-pair), while `lastOutSeq` resets to 0 so phone edits
                // made since an older Mac backup still sync to a restored Mac. Clear `upToOutSeq` on each
                // preserved parcel so acknowledging it does not advance `lastOutSeq` past older local edits.
                meta.pendingOutboundQueue = meta.pendingOutboundQueue.map(Self.withoutPosition)
                meta.pendingOutboundBatch = meta.pendingOutboundBatch.map(Self.withoutPosition)
                meta.scopeUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: meta.scopeUpdatedAt)
                meta.hasUnpushedScopeChange = true
            } else {
                meta.pendingOutboundBatch = nil
                meta.pendingOutboundBatchID = nil
                meta.pendingOutboundQueue = []
                if let before = persistedState.removedMacs?.removeValue(forKey: result.peerID) {
                    meta.syncedPlayBaselineByTrackID = before.playBaselines
                    meta.acknowledgedStatChangeIDs = before.acknowledgedStatChangeIDs
                    meta.pendingOutboundQueue = before.pendingPlays
                    meta.syncedTrackIDs = before.trackIDs ?? []
                }
            }
            persistedState.peerMetadata[result.peerID] = meta
            savePersistedState()

            // Stop was about an earlier sync. A Mac that was just paired sends its music.
            stoppedByUser = false
            try await reloadPairedPeers()
            if case .pairing = phase { phase = .idle }
        } catch {
            // The pairing page shows what went wrong. The state here goes back to what it was before.
            if case .pairing = phase { phase = previousPhase == .pairing ? .idle : previousPhase }
            if Task.isCancelled { throw CancellationError() }
            throw plainPairingError(error, mac: mac)
        }
    }

    /// The wrong code already fails while the connection is made, which would otherwise read like a Wi-Fi problem.
    func plainPairingError(_ error: any Error, mac: SyncDiscoveredMac) -> any Error {
        if case SyncTransferError.remoteError(let message) = error {
            switch message.code {
            case .pairingExpired: return SyncPairingError.expired
            case .pairingLockedOut: return SyncPairingError.lockedOut
            case .pairingAlreadyUsed: return SyncPairingError.alreadyConsumed
            case .pairingInvalidCode: return MobileSyncClientError.codeNotAccepted
            default: return error
            }
        }
        guard let transfer = error as? SyncTransferError else { return error }
        if transfer.isHandshakeFailure { return MobileSyncClientError.codeNotAccepted }
        switch transfer {
        case .connectionClosed, .connectionFailed:
            if isLocalNetworkOff { return MobileSyncClientError.localNetworkOff }
            // The Mac announces whether it shows a code, and is still in reach, so Wi-Fi is not the problem.
            let current = discoveredMacs.first { $0.peerID == mac.peerID }
            return current?.isPairingOpen == false ? MobileSyncClientError.macShowsNoCode : error
        default:
            return error
        }
    }

    /// The batch of a Mac that is paired again. It starts from the beginning of the change log, so the batch must not move
    /// the position past older edits.
    nonisolated private static func withoutPosition(_ batch: MobilePendingOutboundBatch) -> MobilePendingOutboundBatch {
        MobilePendingOutboundBatch(
            payload: batch.payload,
            pushedBaselineByTrackID: batch.pushedBaselineByTrackID,
            statChangeIDs: batch.statChangeIDs,
            upToOutSeq: 0,
            studioUpdatedAt: batch.studioUpdatedAt
        )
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
            // Its last writes would bring the removed Mac back.
            await activeSyncTask?.value
            stoppedByUser = false
        }
        try? pskStore.deletePSK(forPeerID: peerIDString)
        try? await database.deleteSyncPeer(peerID: peerIDString)
        cachedEndpointsByPeerID.removeValue(forKey: peerIDString)
        if let meta = persistedState.peerMetadata.removeValue(forKey: peerIDString) {
            let queue = [meta.pendingOutboundBatch].compactMap { $0 } + meta.pendingOutboundQueue
            persistedState.removedMacs = (persistedState.removedMacs ?? [:]).merging([peerIDString: MobileRemovedMac(
                playBaselines: meta.syncedPlayBaselineByTrackID,
                acknowledgedStatChangeIDs: meta.acknowledgedStatChangeIDs,
                pendingPlays: queue.filter { !$0.payload.playDeltas.isEmpty }.map {
                    // Everything else is sent again from the change log.
                    MobilePendingOutboundBatch(
                        payload: SyncMutationPushMessage(
                            batchID: $0.payload.batchID, originDeviceID: $0.payload.originDeviceID, playDeltas: $0.payload.playDeltas
                        ),
                        pushedBaselineByTrackID: $0.pushedBaselineByTrackID, statChangeIDs: $0.statChangeIDs,
                        upToOutSeq: 0, studioUpdatedAt: nil
                    )
                },
                trackIDs: meta.syncedTrackIDs
            )]) { _, new in new }
        }
        chosenScopes.removeValue(forKey: peerIDString)
        answeredWishes.removeValue(forKey: peerIDString)
        lastAutoSyncCompletedAtByPeer.removeValue(forKey: peerIDString)
        lastAutoSyncStartedAtByPeer.removeValue(forKey: peerIDString)
        await reconcilePeerStatsAfterUnpair()
        savePersistedState()

        if activeCheckpoint?.peerID == peerIDString {
            backgroundTasks.checkpointStore.clear()
            activeCheckpoint = nil
        }

        try? await reloadPairedPeers()
        if pairedPeers.isEmpty {
            await backgroundTasks.updateOvernightTopUpSchedule(enabled: false)
        }
        if !isActivelySyncing { phase = .idle }
    }

    /// Reconciles per-peer play baselines and acknowledged `play_stat_changes` after a peer is removed,
    /// preventing already-acknowledged skips or plays from being double-counted on remaining peers.
    private func reconcilePeerStatsAfterUnpair() async {
        let remainingPeerIDs = Set((try? await database.fetchSyncPeers().map(\.peerID)) ?? [])
        guard !remainingPeerIDs.isEmpty else { return }

        if let allEvents = try? await database.fetchPlayStatChanges(since: nil) {
            if allEvents.isEmpty {
                for peerID in remainingPeerIDs {
                    persistedState.peerMetadata[peerID]?.acknowledgedStatChangeIDs.removeAll()
                }
            } else {
                var readyToClearIDs: [UUID] = []
                for ev in allEvents {
                    let owners = owningPeerIDs(forTrackID: ev.trackID, activePeerIDs: remainingPeerIDs)
                    let allAcked = !owners.isEmpty && owners.allSatisfy { ownerID in
                        persistedState.peerMetadata[ownerID]?.acknowledgedStatChangeIDs.contains(ev.id) == true
                    }
                    if allAcked {
                        readyToClearIDs.append(ev.id)
                    }
                }
                var clearedSet = Set<UUID>()
                if !readyToClearIDs.isEmpty {
                    if (try? await database.clearPlayStatChanges(ids: readyToClearIDs)) != nil {
                        clearedSet = Set(readyToClearIDs)
                    }
                }
                let survivingIDs = Set(allEvents.map(\.id)).subtracting(clearedSet)
                for peerID in remainingPeerIDs {
                    persistedState.peerMetadata[peerID]?.acknowledgedStatChangeIDs.formIntersection(survivingIDs)
                }
            }
        }

        var candidateTrackIDs = Set<UUID>()
        for peerID in remainingPeerIDs {
            if let baselines = persistedState.peerMetadata[peerID]?.syncedPlayBaselineByTrackID {
                candidateTrackIDs.formUnion(baselines.keys)
            }
        }
        if !candidateTrackIDs.isEmpty,
           let currentTracks = try? await database.fetchTracks(ids: Array(candidateTrackIDs)) {
            let globalBaseByID = Dictionary(
                currentTracks.map { ($0.id, $0.playCountSyncedBaseline) },
                uniquingKeysWith: { first, _ in first }
            )
            for trackID in candidateTrackIDs {
                guard let globalBase = globalBaseByID[trackID] else {
                    for peerID in remainingPeerIDs {
                        persistedState.peerMetadata[peerID]?.syncedPlayBaselineByTrackID.removeValue(forKey: trackID)
                    }
                    continue
                }
                let owners = owningPeerIDs(forTrackID: trackID, activePeerIDs: remainingPeerIDs)
                let minOwnerBase = owners.map { ownerID -> Int in
                    max(globalBase, persistedState.peerMetadata[ownerID]?.syncedPlayBaselineByTrackID[trackID] ?? 0)
                }.min() ?? globalBase
                var effectiveGlobal = globalBase
                if minOwnerBase > globalBase {
                    if (try? await database.updatePlayCountSyncedBaseline(trackID: trackID, baseline: minOwnerBase)) != nil {
                        effectiveGlobal = minOwnerBase
                    }
                }
                for peerID in remainingPeerIDs {
                    if (persistedState.peerMetadata[peerID]?.syncedPlayBaselineByTrackID[trackID] ?? 0) <= effectiveGlobal {
                        persistedState.peerMetadata[peerID]?.syncedPlayBaselineByTrackID.removeValue(forKey: trackID)
                    }
                }
            }
        }
    }

    // MARK: - Bidirectional Scope Editing

    public func scope(forPeerID peerID: String?) -> SyncScopeConfiguration {
        let resolvedID = peerID ?? selectedScopePeerID ?? pairedPeers.first?.peerID
        if let resolvedID,
           let matched = pairedPeers.first(where: { $0.peerID == resolvedID }) {
            return matched.scope
        }
        return scope
    }

    public func updateScope(_ newScope: SyncScopeConfiguration) async {
        await updateScope(newScope, forPeerID: selectedScopePeerID)
    }

    public func updateScope(_ newScope: SyncScopeConfiguration, forPeerID peerID: String?) async {
        guard let targetPeerID = await saveScope(newScope, forPeerID: peerID) else { return }
        await sendScope(newScope, toPeerID: targetPeerID)
    }

    /// Keeps the choice on this device, which is quick. Returns the Mac that has to be told.
    func saveScope(_ newScope: SyncScopeConfiguration, forPeerID peerID: String?) async -> String? {
        let targetPeerID = peerID ?? selectedScopePeerID ?? pairedPeers.first?.peerID
        if targetPeerID == nil || targetPeerID == (selectedScopePeerID ?? pairedPeers.first?.peerID) {
            scope = newScope
        }
        if case .storageFull = phase {
            phase = .idle
        }
        updateForegroundKeepAwake()
        stoppedByUser = false

        guard let targetPeerID,
              var targetPeer = pairedPeers.first(where: { $0.peerID == targetPeerID }) else {
            await backgroundTasks.updateOvernightTopUpSchedule(enabled: newScope.allowOvernightChargingTopUp)
            return nil
        }

        let previousAAC = targetPeer.scope.saveSpaceTranscodeAAC256
        let choosesOtherMusic = !Self.selectsSameMusic(targetPeer.scope, newScope)
        targetPeer.scope = newScope
        // Noted before anything waits, so that a sync that is just ending does not write the old choice back.
        chosenScopes[targetPeer.peerID] = newScope
        var meta = persistedState.peerMetadata[targetPeer.peerID] ?? MobilePeerSyncMetadata()
        meta.scopeUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: meta.scopeUpdatedAt)
        meta.hasUnpushedScopeChange = true
        // Another choice asks for deleted music back. What is deleted from now on stays away, however often the next
        // syncs are cut.
        if choosesOtherMusic { meta.removedOnDeviceTrackIDs = [] }
        if previousAAC && !newScope.saveSpaceTranscodeAAC256 {
            meta.needsLosslessUpgrade = true
        }
        persistedState.peerMetadata[targetPeer.peerID] = meta
        try? await database.upsertSyncPeer(targetPeer)

        try? await reloadPairedPeers()
        await savePersistedStateInBackground().value
        await refreshOvernightScheduleFromPairedPeers()
        return targetPeer.peerID
    }

    /// Tells the paired Mac right away if it is in reach. Otherwise the next sync does.
    func sendScope(_ newScope: SyncScopeConfiguration, toPeerID peerID: String) async {
        guard !isActivelySyncing,
              let endpoint = resolveSyncEndpoint(forPeerID: peerID) else {
            return
        }
        let session = SyncClientSession(
            endpoint: endpoint,
            serverPeerID: peerID,
            clientPeerID: localPeerID,
            pskStore: pskStore
        )
        let askedAt = persistedState.peerMetadata[peerID]?.scopeUpdatedAt
        do {
            try await session.connect(timeoutSeconds: 8.0)
            defer { Task { await session.disconnect() } }
            let resp = try await session.updateScope(newScope)
            applyScopeResponse(resp, forPeerID: peerID, markSynced: true, askedAt: askedAt)
        } catch {
            // Leave `hasUnpushedScopeChange = true` so the next sync pushes this scope via LWW.
        }
        // Choosing different music should fetch it now, not the next time the Mac comes into range.
        if hasPendingScopeChange(forPeerID: peerID) {
            scheduleAutoSyncIfEligible(for: discoveredMacs)
        }
    }

    private func refreshOvernightScheduleFromPairedPeers() async {
        let anyOvernight = pairedPeers.contains { $0.scope.allowOvernightChargingTopUp }
        await backgroundTasks.updateOvernightTopUpSchedule(enabled: anyOvernight)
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
        guard let task = await startSync(preferredPeerIDString: preferredPeerIDString) else { return }
        await task.value
        if activeSyncTask == task { activeSyncTask = nil }
    }

    /// The Mac the status on the Mac Sync page is about. "Try Again" means this one, not another paired Mac.
    private(set) var lastTriedPeerID: String?

    /// Starts one sync at a time: a second request while one is starting or running does nothing, and one right
    /// after Stop waits until the stopped sync has ended.
    private func startSync(preferredPeerIDString: String?) async -> Task<Void, Never>? {
        guard !isActivelySyncing, !isStartingSync else { return nil }
        isStartingSync = true
        defer { isStartingSync = false }
        stoppedByUser = false
        await activeSyncTask?.value

        do {
            try await reloadPairedPeers()
        } catch {
            phase = .error(UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not load paired Macs."),
                nearbyDevice: true
            ))
            return nil
        }

        guard let peer = selectTargetPeerForSync(preferredPeerID: preferredPeerIDString) else {
            phase = .error(MobileSyncClientError.noPairedMac.localizedDescription)
            return nil
        }

        if peer.peerID != lastTriedPeerID { triesAfterBreak = nil }
        lastTriedPeerID = peer.peerID

        guard let endpoint = resolveSyncEndpoint(forPeerID: peer.peerID) else {
            let reason: MobileSyncClientError = isLocalNetworkOff ? .localNetworkOff : .pairedMacNotInRange(peer.displayName)
            phase = .error(reason.localizedDescription)
            return nil
        }

        answeredWishes[peer.peerID] = discoveredMacs.first { $0.peerID == peer.peerID }?.wish ?? ""
        phase = .syncing(completed: 0, total: 0, bytesPerSecond: 0, currentTrackTitle: nil)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.syncWithPeer(
                    peerID: peer.peerID,
                    endpoint: endpoint,
                    prioritizedTrackIDs: self.prioritizedTrackIDs
                )
            } catch SyncTransferError.storageFull(let required, let available, let shortfall) {
                let needed = shortfall > 0 ? shortfall : max(1, required - available)
                self.phase = .storageFull(neededBytes: needed, availableBytes: available)
            } catch where error is CancellationError || Task.isCancelled {
                if !self.isBackgroundExpirationActive {
                    self.phase = .idle
                }
            } catch {
                if !self.isBackgroundExpirationActive {
                    self.phase = .error(self.plainSyncError(error, peerName: peer.displayName))
                    self.tryAgainAfterBreak(error, peerID: peer.peerID)
                }
            }
        }
        activeSyncTask = task
        return task
    }

    /// The first sync of a large library takes hours. One short gap in the Wi-Fi must not end it until somebody looks at the
    /// screen: the Mac did not go away, so the search does not find it anew. Without a new song it is tried three times.
    private func tryAgainAfterBreak(_ error: any Error, peerID: String) {
        guard autoSyncEnabled, isAppInForeground, !stoppedByUser, let tries = triesAfterBreak, tries < 3,
              let transfer = error as? SyncTransferError, !transfer.isRefusedKey else { return }
        switch transfer {
        case .connectionClosed, .connectionFailed: break
        default: return
        }
        triesAfterBreak = tries + 1
        autoSyncDebounceTask?.cancel()
        let pause = UInt64(max(0.05, autoSyncCooldownSeconds) * 1_000_000_000)
        autoSyncDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: pause)
            guard !Task.isCancelled, let self, self.autoSyncEnabled, self.isAppInForeground, !self.isActivelySyncing,
                  !self.stoppedByUser, self.pairedPeers.contains(where: { $0.peerID == peerID }) else { return }
            self.lastAutoSyncStartedAtByPeer[peerID] = Date()
            await self.syncNow(preferredPeerIDString: peerID)
        }
    }

    func plainSyncError(_ error: any Error, peerName: String) -> String {
        var shown = error
        if let transfer = error as? SyncTransferError, transfer.isRefusedKey {
            shown = MobileSyncClientError.macForgotThisDevice(peerName)
        } else if let message = error as? SyncErrorMessage, message.code == .unauthorized {
            shown = MobileSyncClientError.macForgotThisDevice(peerName)
        } else if case SyncTransferError.remoteError(let message) = error, message.code == .unauthorized {
            shown = MobileSyncClientError.macForgotThisDevice(peerName)
        } else if isLocalNetworkOff, error is SyncTransferError {
            shown = MobileSyncClientError.localNetworkOff
        }
        return UserFacingErrorFormatter.format(
            shown,
            fallback: String(localized: "Could not finish syncing with your Mac. Try again."),
            nearbyDevice: true
        )
    }

    /// Stop came after every wish that is announced now, so none of them starts the sync again.
    private func noteStop() {
        stoppedByUser = true
        for mac in discoveredMacs { answeredWishes[mac.peerID] = mac.wish ?? "" }
    }

    public func cancelSync() {
        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        isBackgroundExpirationActive = false
        if isActivelySyncing { noteStop() }
        activeSyncTask?.cancel()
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
        try Task.checkCancellation()

        cachedEndpointsByPeerID[peerID] = endpoint
        activeSyncPeerID = peerID
        isBackgroundExpirationActive = false
        sidecarSyncWarning = nil
        failedTransferSummary = nil
        // Said again below while it is still true.
        skippedUnsupportedSummary = nil

        let session = SyncClientSession(
            endpoint: endpoint,
            serverPeerID: peerID,
            clientPeerID: localPeerID,
            pskStore: pskStore
        )
        activeSession = session

        phase = .syncing(completed: 0, total: 0, bytesPerSecond: 0, currentTrackTitle: nil)
        updateForegroundKeepAwake()

        // Changes from the Mac are saved before the first song arrives. When the sync ends early they are shown too.
        var hasNewsForLibrary = false
        defer {
            activeSession = nil
            activeSyncPeerID = nil
            isExchangingChanges = false
            if hasNewsForLibrary {
                notificationCenter.post(name: .sonoKeepMobileLibraryDidChange, object: nil)
            }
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
            let answer = try await session.hello(SyncHelloMessage(
                peerID: localPeerID,
                displayName: localDisplayName,
                deviceModel: localDeviceModel,
                latestChangeSeq: localLatestSeq,
                availableStorageBytes: availableBytes
            ))
            if triesAfterBreak == nil { triesAfterBreak = 0 }
            let known = peer.lastInSeq
            peer.lastInSeq = Self.firstChangeToAskFor(known: known, latestOnMac: answer.latestChangeSeq)
            let latestBefore = persistedState.peerMetadata[peer.peerID]?.latestNumberOnMac ?? 0
            if Self.firstChangeToAskFor(known: latestBefore, latestOnMac: answer.latestChangeSeq) < latestBefore { peer.lastInSeq = 0 }
            if try await macHasAnotherPast(session: session, peer: peer) { peer.lastInSeq = 0 }
            // An older backup on the Mac does not have what this device has sent since then, so that is sent again. The
            // newer edit wins, as always.
            if peer.lastInSeq < known {
                peer.lastOutSeq = 0
                persistedState.peerMetadata[peer.peerID]?.latestNumberOnMac = nil
                // What still waits from before must not say that everything up to it has been sent.
                if let waiting = persistedState.peerMetadata[peer.peerID]?.pendingOutboundQueue, !waiting.isEmpty {
                    persistedState.peerMetadata[peer.peerID]?.pendingOutboundQueue = waiting.map(Self.withoutPosition)
                }
            }
            try Task.checkCancellation()

            // 2. Bidirectional LWW scope sync
            let priorAACPreference = persistedState.peerMetadata[peer.peerID]?.lastSyncedScope?.saveSpaceTranscodeAAC256
                ?? peer.scope.saveSpaceTranscodeAAC256
            let negotiatedScope = try await reconcileScope(session: session, peer: &peer)
            if priorAACPreference && !negotiatedScope.saveSpaceTranscodeAAC256 {
                var meta = persistedState.peerMetadata[peer.peerID] ?? MobilePeerSyncMetadata()
                meta.needsLosslessUpgrade = true
                persistedState.peerMetadata[peer.peerID] = meta
                savePersistedStateInBackground()
            }
            let forceLosslessUpgradePull = !negotiatedScope.saveSpaceTranscodeAAC256
                && (persistedState.peerMetadata[peer.peerID]?.needsLosslessUpgrade == true)
            try Task.checkCancellation()

            // 3. Push mobile changes since lastOutSeq (paginated + exact-payload idempotent batchID)
            isExchangingChanges = true
            let pushStats = try await pushOutboundMutations(
                session: session,
                peer: &peer
            )
            let pushedCount = pushStats.totalApplied
            try Task.checkCancellation()

            // 4. Pull Mac change_log deltas since lastInSeq (or full scoped catalog when upgrading AAC-256 back to lossless)
            let metaBeforePull = persistedState.peerMetadata[peer.peerID]
            let pullsForMissingHashes = Self.shouldRetryMissingHashPull(
                missingHashIDs: metaBeforePull?.missingHashTrackIDs ?? [],
                lastRetryAt: metaBeforePull?.lastMissingHashFullPullAt,
                now: Date()
            )
            let pullsFullScope = (metaBeforePull?.needsFullScopePull == true) || pullsForMissingHashes
            let pullOutcome = try await pullRemoteChanges(
                session: session,
                peer: &peer,
                forceFullCatalogSync: forceLosslessUpgradePull,
                includeFullScope: pullsFullScope
            )
            if persistedState.peerMetadata[peer.peerID]?.pendingOutboundQueue.isEmpty == false {
                _ = try await pushOutboundMutations(session: session, peer: &peer)
            }
            // Playlists count too: often only a playlist changed on the Mac, and its songs are here already.
            hasNewsForLibrary = pullOutcome.metadataUpdatedCount > 0 || pullOutcome.playlistsChangedCount > 0
            try Task.checkCancellation()

            isExchangingChanges = false

            // Songs that failed last time, unless the Mac just sent a newer version or removed them. A full pull lists
            // everything that still belongs on this device, so nothing is carried over.
            let tracksToRetry = pullsFullScope || forceLosslessUpgradePull
                ? []
                : (persistedState.peerMetadata[peer.peerID]?.tracksToRetry ?? [])
                    .filter { !pullOutcome.replacedOrRemovedTrackIDs.contains($0.id) }
            let retryRecordsAreOutdated = tracksToRetry.contains { pullOutcome.mentionedTrackIDs.contains($0.id) }

            // 5. Execute prioritized play-as-it-arrives audio & artwork transfer
            let effectivePriorityIDs = overridePriorityIDs ?? self.prioritizedTrackIDs
            let plan = try await scheduler.buildPlan(
                incomingTracks: pullOutcome.tracksNeedingAudioOrCommit + tracksToRetry,
                updatedTracks: pullOutcome.updatedTracks,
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
                wasDeletedHere: { [weak self] trackID in
                    guard let manager = self else { return false }
                    return await MainActor.run {
                        manager.persistedState.peerMetadata[peerID]?.removedOnDeviceTrackIDs.contains(trackID) == true
                    }
                },
                playerTakesFile: { [weak self] song in
                    guard let manager = self else { return true }
                    return await MainActor.run { manager.playerTakesFile?(song) ?? true }
                },
                onProgress: { [weak self] progress in
                    guard let manager = self else { return }
                    await MainActor.run {
                        // A late report must not bring back the progress bar of a sync that was stopped or has ended.
                        guard manager.activeSession === session, !manager.isBackgroundExpirationActive else { return }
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
                        // Changed in place: a copy of the whole set for every song is slow in a big library.
                        manager.persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()]
                            .syncedTrackIDs.insert(track.id)
                        manager.triesAfterBreak = 0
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

            // Before the listening history goes to the Mac, which would get it for a song it does not know.
            if await joinOwnCopies(from: peerID) { hasNewsForLibrary = true }

            // 5.5 Additive SKS3 collector sidecar sync (play_history/events, album notes, physical editions,
            // bookmarks, practice loops, marginalia, saved queues, hearing dose, and tombstones).
            // Never silently swallow failures: surface explicit status warnings if sidecar exchange fails.
            var runSidecarWarning: String? = nil
            do {
                _ = try await syncSidecarBundle(using: session, scope: negotiatedScope)
            } catch is CancellationError {
                throw CancellationError()
            } catch SyncTransferError.unexpectedResponse(_) {
                runSidecarWarning = String(localized: "Your music synced, but notes and listening history did not. Update SonoKeep on your Mac to sync those too.")
            } catch SyncTransferError.remoteError(let message) where message.code == .protocolViolation {
                runSidecarWarning = String(localized: "Your music synced, but notes and listening history did not. Update SonoKeep on your Mac to sync those too.")
            } catch {
                let formatted = UserFacingErrorFormatter.format(
                    error,
                    fallback: String(localized: "Your music synced, but notes and listening history could not finish syncing."),
                    nearbyDevice: true
                )
                runSidecarWarning = formatted
            }
            sidecarSyncWarning = runSidecarWarning

            // 6. Finalize watermarks and persist peer state.
            // Never jump `peer.lastOutSeq` to `postPullLocalSeq`: edits made during the transfer
            // remain pending for the next sync, while pulled rows carry `originDeviceID = peer.peerID`.
            peer.lastInSeq = max(peer.lastInSeq, pullOutcome.latestServerSeq)
            peer.lastSyncAt = Date()
            peer.scope = negotiatedScope
            try await database.upsertSyncPeer(withNewestScope(peer))

            let receipt = MobileLastSyncReceipt(
                completedAt: peer.lastSyncAt ?? Date(),
                peerName: peer.displayName,
                pushedPlayDeltas: pushStats.playDeltas,
                pushedRatingsAndLoves: pushStats.ratingsAndLoves,
                pushedTagEdits: pushStats.tagEdits,
                pushedPlaylists: pushStats.playlists,
                pulledAudioTracks: execution.downloadedAudioCount + execution.deduplicatedAudioCount,
                pulledMetadataUpdates: pullOutcome.metadataUpdatedCount,
                pulledPlaylists: pullOutcome.playlistsChangedCount,
                studioSynced: pushStats.studioSynced || pullOutcome.studioApplied
            )
            lastSyncReceipt = receipt
            persistedState.lastSyncReceipt = receipt

            if activeCheckpoint == nil || activeCheckpoint?.peerID == peerID {
                backgroundTasks.checkpointStore.clear()
                activeCheckpoint = nil
            }
            let allFailedTracks = execution.failedTracks + plan.missingHashTracks
            lastSyncDate = peer.lastSyncAt
            lastAutoSyncCompletedAtByPeer[peerID] = Date()
            triesAfterBreak = nil
            if persistedState.peerMetadata[peerID]?.needsLosslessUpgrade == true {
                persistedState.peerMetadata[peerID]?.needsLosslessUpgrade = false
            }
            // Keep the flag if the scope was edited while this sync was running.
            if persistedState.peerMetadata[peerID]?.hasUnpushedScopeChange != true {
                persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()].needsFullScopePull = retryRecordsAreOutdated
            }
            let currentMissingHashIDs = Set(plan.missingHashTracks.map(\.id))
            let updatedMissingHash = Self.updatedMissingHashRetryState(
                previousIDs: metaBeforePull?.missingHashTrackIDs ?? [],
                previousRetryAt: metaBeforePull?.lastMissingHashFullPullAt,
                currentIDs: currentMissingHashIDs,
                didPerformFullPull: pullsFullScope,
                now: Date()
            )
            persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()].missingHashTrackIDs = updatedMissingHash.ids
            persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()].lastMissingHashFullPullAt = updatedMissingHash.lastRetryAt
            if let latestChange = pullOutcome.latestChange {
                persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()].lastChange = latestChange
            }
            let deletedHere = persistedState.peerMetadata[peerID]?.removedOnDeviceTrackIDs ?? []
            let songsToRetry = (execution.failedTracks + execution.tracksOverSpaceLimit)
                .filter { !deletedHere.contains($0.id) }
            persistedState.peerMetadata[peerID, default: MobilePeerSyncMetadata()].tracksToRetry = songsToRetry
            // Everything the Mac has for this device is here or in that list, so no other half-loaded file will be
            // finished. With a second Mac one could belong to a sync with it that was cut.
            if persistedState.peerMetadata.keys.allSatisfy({ $0 == peerID }) {
                ResumableFileWriter.removeAbandonedParts(
                    in: scheduler.stagingDirectoryURL,
                    keeping: Set(songsToRetry.flatMap { [$0.contentSHA256, $0.fileHash].compactMap { $0 } })
                )
            }
            let failures = [
                Self.formatFailedSummary(tracks: allFailedTracks),
                Self.formatOverLimitSummary(tracks: execution.tracksOverSpaceLimit)
            ].compactMap { $0 }
            failedTransferSummary = failures.isEmpty ? nil : failures.joined(separator: "\n")
            await savePersistedStateInBackground().value
            try await reloadPairedPeers()
            await refreshScopeCatalogIfInUse()

            backgroundTasks.finishContinuedTask(success: true)
            phase = .idle
            let anotherMacWaits = pairedPeers.contains {
                lastTurn(of: $0.peerID) == nil && isPeerInRange($0.peerID)
            }
            if anotherMacWaits || persistedState.peerMetadata[peerID]?.hasUnpushedScopeChange == true {
                // The user changed what to sync while this sync was running, or a second Mac has had no turn yet.
                scheduleAutoSyncIfEligible(for: discoveredMacs)
            }

            if !execution.committedTrackIDs.isEmpty { hasNewsForLibrary = true }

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
                latestOutSeq: peer.lastOutSeq,
                sidecarSyncWarning: runSidecarWarning,
                failedTrackCount: allFailedTracks.count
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
        } catch SyncTransferError.remoteError(let message) where message.code == .stopped {
            // Cancel on the Mac is the same as Stop here.
            savePersistedState()
            noteStop()
            backgroundTasks.finishContinuedTask(success: false)
            phase = .idle
            throw CancellationError()
        } catch where error is CancellationError || Task.isCancelled {
            // Stop closes the connection, so the transfer often ends with a connection error first.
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
            phase = .error(plainSyncError(error, peerName: peer.displayName))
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

        // Songs that left another way since, for example with their linked folder, must not stay listed for ever.
        forgetPendingDeletions(consentedTrackIDs.subtracting(localTrackIDs))
        guard !decision.allowedToDelete.isEmpty else {
            return decision
        }

        let deleteSet = Set(decision.allowedToDelete)
        await settlePlaylists(beforeRemoving: deleteSet)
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
        await refreshScopeCatalogIfInUse()
        if leftover > 0 { throw MusicCleanupError(count: leftover) }
        return decision
    }

    /// Called before the user deletes songs from this device. A song that was taken out of a playlist by hand is noted
    /// now, while it is still here. Afterwards it would look like one that only made room, and those stay in the
    /// playlist on the Mac.
    func settlePlaylists(beforeRemoving ids: Set<UUID>) async {
        for (playlistID, known) in persistedState.playlistSnapshots {
            // A sync changes playlists and their snapshots one after the other, so they may not fit together at that moment.
            // While the songs arrive, which can take hours, they do.
            guard !isExchangingChanges else { return }
            guard !ids.isDisjoint(with: known.liveTrackIDs),
                  let playlist = (try? await database.fetchManualPlaylist(id: playlistID)) ?? nil,
                  let settled = try? await buildUpdatedPlaylistSnapshot(for: playlist),
                  !isExchangingChanges, persistedState.playlistSnapshots[playlistID] == known,
                  settled != known else { continue }
            persistedState.playlistSnapshots[playlistID] = settled
        }
        savePersistedStateInBackground()
    }

    /// Called when the user deletes songs in the library, so the next sync doesn't bring them back.
    func noteTracksRemovedOnDevice(_ ids: Set<UUID>) {
        forgetPendingDeletions(ids)
        guard !ids.isEmpty, !persistedState.peerMetadata.isEmpty else { return }
        for key in persistedState.peerMetadata.keys {
            // Not only `syncedTrackIDs`: that set is empty for music synced by older versions.
            persistedState.peerMetadata[key]?.removedOnDeviceTrackIDs.formUnion(ids)
            persistedState.peerMetadata[key]?.syncedTrackIDs.subtract(ids)
            persistedState.peerMetadata[key]?.tracksToRetry.removeAll { ids.contains($0.id) }
        }
        // Plays of a deleted song go to the Macs that are left, as they always did.
        for key in (persistedState.removedMacs ?? [:]).keys { persistedState.removedMacs?[key]?.trackIDs?.subtract(ids) }
        savePersistedStateInBackground()
    }

    /// These songs are gone from this device, so there is nothing left to ask.
    private func forgetPendingDeletions(_ ids: Set<UUID>) {
        guard pendingDeletions.contains(where: { ids.contains($0.trackID) }) else { return }
        pendingDeletions.removeAll { ids.contains($0.trackID) }
        persistedState.pendingDeletions = pendingDeletions
        savePersistedStateInBackground()
    }

    /// Dismisses pending removal prompts so the user explicitly keeps those songs on device.
    public func dismissPendingDeletions(_ trackIDsToKeep: Set<UUID>) {
        pendingDeletions.removeAll { trackIDsToKeep.contains($0.trackID) }
        persistedState.pendingDeletions = pendingDeletions
        savePersistedState()
    }

    // MARK: - App Lifecycle & Background Processing Hooks

    public func handleAppDidEnterBackground() {
        guard isAppInForeground else { return }
        isAppInForeground = false
        stoppedByUser = false
        backgroundTasks.restoreIdleTimer()

        autoSyncDebounceTask?.cancel()
        autoSyncDebounceTask = nil
        staleDiscoveryGraceTask?.cancel()
        staleDiscoveryGraceTask = nil
        if !isOvernightDiscoveryActive {
            let wantsDiscovery = isDiscoveryActive
                || !discoveryViewers.isEmpty
                || (!pairedPeers.isEmpty && autoSyncEnabled)
            if wantsDiscovery {
                discoverySuspendedInBackground = true
            }
            if isDiscoveryActive {
                isDiscoveryActive = false
            }
            // Stop Bonjour browsing in background to save battery; keep `cachedEndpointsByPeerID`
            // intact so iOS 26 `BGContinuedProcessingTask` transfers can still resolve their peer.
            peerBrowser.stop()
        }

        if case .syncing = phase {
            // Also on iOS 26: until the task below runs, or when iOS refuses it, this keeps the sync alive for a moment
            // and lets it stop cleanly.
            beginLegacyBackgroundSyncWindowIfNeeded()
            requestContinuedProcessingWhileSyncing()
        }

        let anyOvernightEnabled = pairedPeers.contains { $0.scope.allowOvernightChargingTopUp }
            || (pairedPeers.isEmpty && scope.allowOvernightChargingTopUp)
        if anyOvernightEnabled && !pairedPeers.isEmpty {
            Task { [weak self] in
                await self?.backgroundTasks.updateOvernightTopUpSchedule(enabled: true)
            }
        }
    }

    /// iOS 26 only starts the task that carries on in the background while the app is still in front.
    public func handleAppWillResignActive() {
        requestContinuedProcessingWhileSyncing()
    }

    private func requestContinuedProcessingWhileSyncing() {
        guard case .syncing(let completed, let total, _, let title) = phase else { return }
        Task { [weak self] in
            await self?.backgroundTasks.requestContinuedProcessing(
                completed: completed,
                total: total,
                currentTrackTitle: title
            )
        }
    }

    public func handleAppDidBecomeActive() {
        let wasInBackground = !isAppInForeground
        isAppInForeground = true
        // Away from home, the Mac has to answer once before it is tried again.
        triesAfterBreak = isActivelySyncing && triesAfterBreak != nil ? 0 : nil
        endLegacyBackgroundTaskIfNeeded()
        updateForegroundKeepAwake()

        let wantsDiscovery = discoverySuspendedInBackground
            || !discoveryViewers.isEmpty
            || (!pairedPeers.isEmpty && autoSyncEnabled)
            || isLocalNetworkOff
        discoverySuspendedInBackground = false

        var restartedDiscovery = false
        if wantsDiscovery {
            if case .idle = phase, !discoveredMacs.isEmpty {
                isDiscoveryActive = true
                peerBrowser.start()
            } else if isLocalNetworkOff || !isDiscoveryActive {
                startDiscovery()
            } else {
                peerBrowser.start()
            }
            restartedDiscovery = true
        } else if case .searching = phase {
            // A search does not survive the app being suspended, or Local Network being turned on in Settings.
            isDiscoveryActive = true
            peerBrowser.start()
            restartedDiscovery = true
        }

        if wasInBackground, restartedDiscovery, !discoveredMacs.isEmpty {
            scheduleStaleDiscoveryGraceClear()
        }

        if case .pausedBackground = phase {
            // The checkpoint is written with the first song. A sync paused before that has none, and with two paired
            // Macs the other one would be asked.
            if let peer = selectTargetPeerForSync(preferredPeerID: lastTriedPeerID),
               resolveSyncEndpoint(forPeerID: peer.peerID) != nil {
                Task { [weak self] in
                    await self?.syncNow(preferredPeerIDString: peer.peerID)
                }
            }
        }
    }

    /// Clears stale Bonjour results if no fresh discovery update arrives after returning from background,
    /// while avoiding UI flicker when a Mac on the same network re-advertises immediately.
    private func scheduleStaleDiscoveryGraceClear() {
        staleDiscoveryGraceTask?.cancel()
        let delayNanos = UInt64(staleDiscoveryGraceSeconds * 1_000_000_000)
        staleDiscoveryGraceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            self.staleDiscoveryGraceTask = nil
            guard self.isAppInForeground, self.isDiscoveryActive, !self.discoveredMacs.isEmpty else { return }
            self.discoveredMacs = []
        }
    }

    /// Attaches a launched iOS 26 `BGContinuedProcessingTask` (or mock in tests) to the active transfer.
    /// Finishes immediately when sync already completed so the background task never hangs until OS timeout.
    public func handleContinuedTaskLaunched(_ handle: any MobileContinuedTaskHandle) {
        if case .syncing(let completed, let total, _, let currentTitle) = phase {
            backgroundTasks.attachContinuedTask(
                handle,
                completed: completed,
                total: total,
                currentTrackTitle: currentTitle
            ) { [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
            return
        }

        let checkpoint = activeCheckpoint ?? backgroundTasks.checkpointStore.load()
        if case .pausedBackground = phase,
           let cp = checkpoint,
           !cp.remainingTrackIDs.isEmpty {
            backgroundTasks.attachContinuedTask(
                handle,
                completed: cp.completedTracks,
                total: cp.totalTracks,
                currentTrackTitle: nil
            ) { [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.syncNow(preferredPeerIDString: cp.peerID)
                if self.backgroundTasks.isContinuedTaskActive {
                    let succeeded: Bool
                    if case .idle = self.phase { succeeded = true } else { succeeded = false }
                    self.backgroundTasks.finishContinuedTask(success: succeeded)
                }
            }
            return
        }

        if case .idle = phase,
           let cp = checkpoint,
           !cp.remainingTrackIDs.isEmpty {
            backgroundTasks.attachContinuedTask(
                handle,
                completed: cp.completedTracks,
                total: cp.totalTracks,
                currentTrackTitle: nil
            ) { [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
            return
        }

        let succeeded: Bool
        if case .idle = phase { succeeded = true } else { succeeded = false }
        handle.finish(success: succeeded)
    }

    /// Called by the `BGContinuedProcessingTask` expiration handler: cancels gracefully without removing
    /// `.skpart` progress, persists the latest checkpoint, and transitions to `.pausedBackground`.
    public func handleBackgroundTaskExpiration() {
        isBackgroundExpirationActive = true
        backgroundTasks.restoreIdleTimer()

        let checkpoint = activeCheckpoint ?? backgroundTasks.checkpointStore.load()
        let remaining: Int
        // The running transfer knows best; the checkpoint can be a few seconds old.
        if case .syncing(let completed, let total, _, _) = phase, total > 0 {
            remaining = max(0, total - completed)
        } else if let cp = checkpoint {
            remaining = cp.remainingTrackIDs.count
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
        // The first sync saves thousands of songs in one go. Asleep in the middle of that, iOS would end the app.
        database.finishRunningChange(within: 2)
        endLegacyBackgroundTaskIfNeeded()
    }

    private func beginLegacyBackgroundSyncWindowIfNeeded() {
        #if canImport(UIKit)
        guard legacyBackgroundTaskID == .invalid else { return }
        legacyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SonoKeepMacSync") { [weak self] in
            // Called on the main thread. The task has to be ended before this returns, or iOS ends the app.
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.backgroundTasks.isContinuedTaskActive {
                    self.endLegacyBackgroundTaskIfNeeded()
                } else {
                    self.handleBackgroundTaskExpiration()
                }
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
        isScopeCatalogInUse = true
        await readScopeCatalog()
    }

    /// Reads the whole library once more, so a sync leaves it alone until a page has asked for the lists.
    private func refreshScopeCatalogIfInUse() async {
        if isScopeCatalogInUse { await readScopeCatalog() }
    }

    private func readScopeCatalog() async {
        do {
            // The lists only show names. The songs of the albums would stay in memory a second time: 65 MB for 50,000.
            let database = self.database
            let (albums, artists) = try await Task.detached(priority: .userInitiated) {
                () -> ([GroupedAlbum], [String]) in
                let albums = try await database.fetchGroupedAlbums(includeOffline: true).map(Self.withoutSongs)
                let artists = Set(albums.map(\.albumArtist).filter { !$0.isEmpty })
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return (albums, artists)
            }.value
            let manualPlaylists = try await database.fetchManualPlaylists()
            let smartPlaylists = try await database.fetchSmartPlaylists()
            availableAlbumsForScope = albums
            availableArtistsForScope = artists
            availableManualPlaylistsForScope = manualPlaylists
            availableSmartPlaylistsForScope = smartPlaylists
        } catch {
            // Keep existing catalog snapshot on transient DB errors.
        }
    }

    nonisolated private static func withoutSongs(_ album: GroupedAlbum) -> GroupedAlbum {
        GroupedAlbum(
            id: album.id, title: album.title, albumArtist: album.albumArtist, releaseType: album.releaseType,
            year: album.year, discCount: album.discCount, trackCount: album.trackCount,
            totalDurationSeconds: album.totalDurationSeconds, artworkHash: album.artworkHash,
            isCompilation: album.isCompilation, isLossless: album.isLossless, isHiRes: album.isHiRes,
            genres: album.genres, tracks: []
        )
    }

    // MARK: - Private Two-Way Sync Helpers

    var isActivelySyncing: Bool {
        if case .syncing = phase { return true }
        return false
    }

    private func reconcileScope(
        session: SyncClientSession,
        peer: inout SyncPeerRecord
    ) async throws -> SyncScopeConfiguration {
        let remoteResp = try await session.getScope()
        // Read after the connection stands: the choice can have changed while the Mac was being reached.
        let meta = persistedState.peerMetadata[peer.peerID] ?? MobilePeerSyncMetadata()
        peer = withNewestScope(peer)

        if meta.hasUnpushedScopeChange {
            let macUnchangedSinceLastSync = (meta.lastSyncedScope == remoteResp.scope)
            let localIsNewer = (meta.scopeUpdatedAt ?? .distantPast) >= (peer.lastSyncAt ?? .distantPast)
            if macUnchangedSinceLastSync || localIsNewer {
                let updatedResp = try await session.updateScope(peer.scope)
                applyScopeResponse(updatedResp, forPeerID: peer.peerID, markSynced: true, askedAt: meta.scopeUpdatedAt)
                peer.scope = updatedResp.scope
                return updatedResp.scope
            }
        }

        // Pull Mac scope directly via LWW when there is no newer local scope edit.
        applyScopeResponse(remoteResp, forPeerID: peer.peerID, markSynced: true, askedAt: meta.scopeUpdatedAt)
        peer.scope = remoteResp.scope
        return remoteResp.scope
    }

    /// Music chosen on this device while a sync runs is newer than the choice that sync started with, so it stays.
    private func withNewestScope(_ peer: SyncPeerRecord) -> SyncPeerRecord {
        guard persistedState.peerMetadata[peer.peerID]?.hasUnpushedScopeChange == true,
              let chosen = chosenScopes[peer.peerID] else { return peer }
        var peer = peer
        peer.scope = chosen
        return peer
    }

    /// - Parameter askedAt: When the choice of music that the Mac answers to was made on this device.
    private func applyScopeResponse(
        _ resp: SyncScopeResponseMessage,
        forPeerID peerID: String,
        markSynced: Bool,
        askedAt: Date?
    ) {
        let choiceIsNewer = persistedState.peerMetadata[peerID]?.scopeUpdatedAt != askedAt
        let selectedID = selectedScopePeerID ?? pairedPeers.first?.peerID
        if choiceIsNewer {
            // The next sync tells the Mac.
        } else if selectedID == nil || selectedID == peerID || pairedPeers.count <= 1 {
            scope = resp.scope
        }
        matchedTrackCount = resp.matchedTrackCount
        estimatedTransferBytes = resp.estimatedTransferBytes
        if resp.skippedUnsupportedCount > 0 {
            skippedUnsupportedSummary = resp.skippedUnsupportedSummary
                ?? String(localized: "Skipped \(countText(resp.skippedUnsupportedCount, "unsupported file")).")
        }

        if markSynced {
            var meta = persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
            if meta.lastSyncedScope?.saveSpaceTranscodeAAC256 == true && !resp.scope.saveSpaceTranscodeAAC256 {
                meta.needsLosslessUpgrade = true
            }
            if meta.lastSyncedScope.map({ Self.selectsSameMusic($0, resp.scope) }) != true {
                meta.needsFullScopePull = true
                if meta.lastSyncedScope != nil { meta.looksForUnchosenSongs = true }
                // Other music chosen on the Mac asks for deleted music back. Going on with an interrupted sync does not, and
                // a choice made here has done so already.
                let chosenHere = meta.hasUnpushedScopeChange
                    ? chosenScopes[peerID] ?? pairedPeers.first { $0.peerID == peerID }?.scope : nil
                if meta.lastSyncedScope != nil, chosenHere.map({ Self.selectsSameMusic($0, resp.scope) }) != true {
                    meta.removedOnDeviceTrackIDs = []
                }
            }
            // Songs that got into "most played" or a smart playlist without a change of their own are in no change log.
            if let selection = resp.selection, selection != meta.lastSelection { meta.needsFullScopePull = true }
            meta.lastSelection = resp.selection
            if !choiceIsNewer {
                meta.hasUnpushedScopeChange = false
                chosenScopes.removeValue(forKey: peerID)
            }
            meta.lastSyncedScope = resp.scope
            persistedState.peerMetadata[peerID] = meta
            savePersistedStateInBackground()
        }

        let anyOvernight = resp.scope.allowOvernightChargingTopUp
            || pairedPeers.contains { $0.peerID != peerID && $0.scope.allowOvernightChargingTopUp }
        Task { [weak self] in
            await self?.backgroundTasks.updateOvernightTopUpSchedule(enabled: anyOvernight)
        }
    }

    private static func selectsSameMusic(_ lhs: SyncScopeConfiguration, _ rhs: SyncScopeConfiguration) -> Bool {
        var lhs = lhs
        lhs.keepScreenAwakeWhileSyncing = rhs.keepScreenAwakeWhileSyncing
        lhs.allowOvernightChargingTopUp = rhs.allowOvernightChargingTopUp
        return lhs == rhs
    }

    private struct OutboundPushStats {
        var totalApplied: Int = 0
        var playDeltas: Int = 0
        var ratingsAndLoves: Int = 0
        var tagEdits: Int = 0
        var playlists: Int = 0
        var studioSynced: Bool = false
    }

    /// Safe per-frame JSON payload ceiling (5.5 MB), leaving >2.8 MB margin below the 8 MiB `SyncWireConstants.maxPayloadLength`.
    internal static let maxOutboundBatchJSONBytes: Int = 5_500_000

    private static func encodedPayloadByteCount(_ message: SyncMutationPushMessage) -> Int {
        (try? SyncFrame.makeJSONEncoder().encode(message).count) ?? Int.max
    }

    /// Groups `items`, in their order, so that `build` with one group stays within `budget`. An item that is too large
    /// alone gets a group of its own. Every item is encoded once: encoding a whole group again for each further item takes
    /// minutes with thousands of songs.
    private static func grouped<T: Encodable>(
        _ items: [T], budget: Int, build: ([T]) -> SyncMutationPushMessage
    ) -> [[T]] {
        guard !items.isEmpty else { return [] }
        let encoder = SyncFrame.makeJSONEncoder()
        let empty = encodedPayloadByteCount(build([]))
        var groups: [[T]] = []
        var current: [T] = []
        var used = empty
        for item in items {
            let size = (try? encoder.encode(item).count) ?? budget
            if !current.isEmpty, used + size > budget {
                groups.append(current)
                current = []
                used = empty
            }
            current.append(item)
            used += size + 1 // The comma before the next one.
        }
        groups.append(current)
        return groups
    }

    /// Deduplicates identical artwork blobs by hash across tag edits and splits oversized batches
    /// into byte-bounded sequential sub-batches so a large album edit can never exceed the 8 MiB SKS2 frame cap.
    internal static func splitOutboundBatch(
        _ batch: MobilePendingOutboundBatch,
        maxPayloadBytes: Int = maxOutboundBatchJSONBytes
    ) -> [MobilePendingOutboundBatch] {
        let budget = max(64 * 1024, min(maxPayloadBytes, Int(SyncWireConstants.maxPayloadLength) - 64 * 1024))
        let src = batch.payload

        // 1. Deduplicate inline artworkData by normalized artworkHash across tagEdits (first track carries bytes).
        var seenArtHashes = Set<String>()
        let dedupedTagEdits: [SyncTrackTagEdit] = src.tagEdits.map { edit in
            guard edit.artworkRemoved != true,
                  let hash = edit.artworkHash?.lowercased(), !hash.isEmpty,
                  let data = edit.artworkData, !data.isEmpty else {
                return edit
            }
            if seenArtHashes.insert(hash).inserted {
                return edit
            }
            return edit.removingInlineArtwork()
        }

        let dedupedPayload = SyncMutationPushMessage(
            batchID: src.batchID,
            originDeviceID: src.originDeviceID,
            playDeltas: src.playDeltas,
            ratingUpdates: src.ratingUpdates,
            lovedUpdates: src.lovedUpdates,
            playlistSnapshots: src.playlistSnapshots,
            tagEdits: dedupedTagEdits,
            studioCustomisation: src.studioCustomisation,
            deletedManualPlaylistIDs: src.deletedManualPlaylistIDs,
            smartPlaylists: src.smartPlaylists,
            deletedSmartPlaylistIDs: src.deletedSmartPlaylistIDs
        )
        let dedupedBatch = MobilePendingOutboundBatch(
            payload: dedupedPayload,
            pushedBaselineByTrackID: batch.pushedBaselineByTrackID,
            statChangeIDs: batch.statChangeIDs,
            upToOutSeq: batch.upToOutSeq,
            studioUpdatedAt: batch.studioUpdatedAt
        )
        if encodedPayloadByteCount(dedupedPayload) <= budget {
            return [dedupedBatch]
        }

        var chunks: [MobilePendingOutboundBatch] = []
        var statIDsRemaining = batch.statChangeIDs
        var remainingBaselines = batch.pushedBaselineByTrackID

        func flushPlayDeltas(_ items: [SyncPlayCountDelta]) {
            func emit(_ slice: [SyncPlayCountDelta], attachStats: Bool) {
                var baselines: [UUID: Int] = [:]
                for d in slice {
                    if let base = remainingBaselines.removeValue(forKey: d.trackID) {
                        baselines[d.trackID] = base
                    }
                }
                let attachedStatIDs = attachStats ? statIDsRemaining : []
                if attachStats { statIDsRemaining = [] }
                let msg = SyncMutationPushMessage(
                    batchID: UUID(),
                    originDeviceID: src.originDeviceID,
                    playDeltas: slice
                )
                chunks.append(MobilePendingOutboundBatch(
                    payload: msg,
                    pushedBaselineByTrackID: baselines,
                    statChangeIDs: attachedStatIDs,
                    upToOutSeq: 0,
                    studioUpdatedAt: nil
                ))
            }
            let groups = grouped(items, budget: budget) {
                SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, playDeltas: $0)
            }
            for (index, group) in groups.enumerated() {
                emit(group, attachStats: index == groups.count - 1)
            }
        }

        // Pack non-tag lightweight metadata (ratings, loved, playlists, deletes, studio) into byte-bounded chunks.
        func flushNonTagMetadata() {
            let fullMeta = SyncMutationPushMessage(
                batchID: UUID(),
                originDeviceID: src.originDeviceID,
                ratingUpdates: src.ratingUpdates,
                lovedUpdates: src.lovedUpdates,
                playlistSnapshots: src.playlistSnapshots,
                studioCustomisation: src.studioCustomisation,
                deletedManualPlaylistIDs: src.deletedManualPlaylistIDs,
                smartPlaylists: src.smartPlaylists,
                deletedSmartPlaylistIDs: src.deletedSmartPlaylistIDs
            )
            let hasAny = !src.ratingUpdates.isEmpty
                || !src.lovedUpdates.isEmpty
                || !src.playlistSnapshots.isEmpty
                || !src.deletedManualPlaylistIDs.isEmpty
                || !src.smartPlaylists.isEmpty
                || !src.deletedSmartPlaylistIDs.isEmpty
                || src.studioCustomisation != nil
            guard hasAny else { return }

            if encodedPayloadByteCount(fullMeta) <= budget {
                chunks.append(MobilePendingOutboundBatch(
                    payload: fullMeta,
                    pushedBaselineByTrackID: [:],
                    statChangeIDs: [],
                    upToOutSeq: 0,
                    studioUpdatedAt: batch.studioUpdatedAt
                ))
                return
            }

            // Fall back to category-by-category chunking when non-tag metadata itself exceeds budget.
            func emitArray<T: Encodable>(_ items: [T], build: ([T]) -> SyncMutationPushMessage) {
                for group in grouped(items, budget: budget, build: build) {
                    chunks.append(MobilePendingOutboundBatch(payload: build(group), pushedBaselineByTrackID: [:], statChangeIDs: [], upToOutSeq: 0, studioUpdatedAt: nil))
                }
            }

            emitArray(src.ratingUpdates) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, ratingUpdates: $0) }
            emitArray(src.lovedUpdates) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, lovedUpdates: $0) }
            // A playlist that is too long for one message goes in parts. Any Mac joins them, because it merges entry by entry.
            emitArray(src.playlistSnapshots.flatMap { $0.parts() }) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, playlistSnapshots: $0) }
            emitArray(src.deletedManualPlaylistIDs) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, deletedManualPlaylistIDs: $0) }
            emitArray(src.smartPlaylists) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, smartPlaylists: $0) }
            emitArray(src.deletedSmartPlaylistIDs) { SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, deletedSmartPlaylistIDs: $0) }
            if let studio = src.studioCustomisation {
                chunks.append(MobilePendingOutboundBatch(
                    payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, studioCustomisation: studio),
                    pushedBaselineByTrackID: [:],
                    statChangeIDs: [],
                    upToOutSeq: 0,
                    studioUpdatedAt: batch.studioUpdatedAt
                ))
            }
        }

        // Ensure a single SyncTrackTagEdit can always fit below the SKS2 frame ceiling.
        func fitSingleTagEdit(_ edit: SyncTrackTagEdit) -> SyncTrackTagEdit {
            let probe = SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, tagEdits: [edit])
            if encodedPayloadByteCount(probe) <= budget {
                return edit
            }
            // Strip oversized inline artwork bytes while preserving artworkHash & all metadata/lyrics.
            let withoutArt = edit.removingInlineArtwork()
            let probeNoArt = SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, tagEdits: [withoutArt])
            if encodedPayloadByteCount(probeNoArt) <= budget {
                return withoutArt
            }
            // Pathological multi-megabyte lyrics fallback so a single corrupt blob can never permanently wedge sync.
            return withoutArt.removingLyrics()
        }

        flushPlayDeltas(src.playDeltas)
        flushNonTagMetadata()

        let tagGroups = grouped(dedupedTagEdits.map(fitSingleTagEdit), budget: budget) {
            SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, tagEdits: $0)
        }
        for group in tagGroups {
            chunks.append(MobilePendingOutboundBatch(
                payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: src.originDeviceID, tagEdits: group),
                pushedBaselineByTrackID: [:],
                statChangeIDs: [],
                upToOutSeq: 0,
                studioUpdatedAt: nil
            ))
        }

        guard !chunks.isEmpty else {
            return [dedupedBatch]
        }

        // Attach remaining baselines, statChangeIDs, and the final `upToOutSeq` watermark strictly to the final chunk
        // so partial failures never advance `peer.lastOutSeq` ahead of unsent sub-batches.
        let lastIdx = chunks.count - 1
        let tail = chunks[lastIdx]
        var mergedBaselines = tail.pushedBaselineByTrackID
        for (k, v) in remainingBaselines { mergedBaselines[k] = v }
        chunks[lastIdx] = MobilePendingOutboundBatch(
            payload: tail.payload,
            pushedBaselineByTrackID: mergedBaselines,
            statChangeIDs: tail.statChangeIDs + statIDsRemaining,
            upToOutSeq: batch.upToOutSeq,
            studioUpdatedAt: tail.studioUpdatedAt
        )
        return chunks
    }

    /// Returns the paired peers known to own `trackID`, falling back to all active paired peers
    /// when ownership is unknown (e.g., deleted tracks or rows synced before per-peer ownership tracking).
    /// Empty for a song that only a Mac has which was removed here.
    private func owningPeerIDs(forTrackID trackID: UUID, activePeerIDs: Set<String>) -> Set<String> {
        let isOfRemovedMac = persistedState.removedMacs?.values.contains { $0.trackIDs?.contains(trackID) == true } == true
        guard activePeerIDs.count > 1 || isOfRemovedMac else { return activePeerIDs }
        var owners = Set<String>()
        for peerID in activePeerIDs where persistedState.peerMetadata[peerID]?.syncedTrackIDs.contains(trackID) == true {
            owners.insert(peerID)
        }
        return owners.isEmpty && !isOfRemovedMac ? activePeerIDs : owners
    }

    private func fetchActivePeerIDs(including peerID: String) async -> Set<String> {
        let stored = (try? await database.fetchSyncPeers().map(\.peerID)) ?? pairedPeers.map(\.peerID)
        var ids = Set(stored)
        ids.insert(peerID)
        return ids
    }

    /// Saves only what belongs to outgoing changes. While they are sent, the user can delete songs or choose other
    /// music, and an older copy of everything would undo that.
    private func storeOutboundState(_ meta: MobilePeerSyncMetadata, forPeerID peerID: String) {
        var current = persistedState.peerMetadata[peerID] ?? MobilePeerSyncMetadata()
        current.pendingOutboundBatch = meta.pendingOutboundBatch
        current.pendingOutboundBatchID = meta.pendingOutboundBatchID
        current.pendingOutboundQueue = meta.pendingOutboundQueue
        current.lastSyncedStudioAppearanceAt = meta.lastSyncedStudioAppearanceAt
        current.syncedPlayBaselineByTrackID = meta.syncedPlayBaselineByTrackID
        current.acknowledgedStatChangeIDs = meta.acknowledgedStatChangeIDs
        current.latestNumberOnMac = meta.latestNumberOnMac
        persistedState.peerMetadata[peerID] = current
    }

    private func commitAcknowledgedOutboundBatch(
        _ batch: MobilePendingOutboundBatch,
        ack: SyncMutationAckMessage,
        peer: inout SyncPeerRecord,
        meta: inout MobilePeerSyncMetadata,
        stats: inout OutboundPushStats
    ) async throws {
        let activePeerIDs = await fetchActivePeerIDs(including: peer.peerID)
        if activePeerIDs.count <= 1 {
            var baselinesToCommit = meta.syncedPlayBaselineByTrackID
            for (trackID, baseline) in batch.pushedBaselineByTrackID {
                baselinesToCommit[trackID] = max(baselinesToCommit[trackID] ?? 0, baseline)
            }
            let ofRemovedMacs = baselinesToCommit.filter { owningPeerIDs(forTrackID: $0.key, activePeerIDs: activePeerIDs).isEmpty }
            for (trackID, baseline) in baselinesToCommit where ofRemovedMacs[trackID] == nil {
                try await database.updatePlayCountSyncedBaseline(trackID: trackID, baseline: baseline)
            }
            meta.syncedPlayBaselineByTrackID = ofRemovedMacs

            let statIDsToClear = Array(Set(batch.statChangeIDs).union(meta.acknowledgedStatChangeIDs))
            if !statIDsToClear.isEmpty {
                try await database.clearPlayStatChanges(ids: statIDsToClear)
            }
            meta.acknowledgedStatChangeIDs.removeAll()
        } else {
            if !batch.pushedBaselineByTrackID.isEmpty {
                let currentTracks = try await database.fetchTracks(ids: Array(batch.pushedBaselineByTrackID.keys))
                let globalBaseByID = Dictionary(
                    currentTracks.map { ($0.id, $0.playCountSyncedBaseline) },
                    uniquingKeysWith: { first, _ in first }
                )
                for (trackID, baseline) in batch.pushedBaselineByTrackID {
                    let updatedPeerBase = max(meta.syncedPlayBaselineByTrackID[trackID] ?? 0, baseline)
                    meta.syncedPlayBaselineByTrackID[trackID] = updatedPeerBase
                    let owners = owningPeerIDs(forTrackID: trackID, activePeerIDs: activePeerIDs)
                    if owners.isEmpty {
                        continue
                    } else if owners.count == 1 {
                        try await database.updatePlayCountSyncedBaseline(trackID: trackID, baseline: updatedPeerBase)
                        meta.syncedPlayBaselineByTrackID.removeValue(forKey: trackID)
                    } else {
                        let globalBase = globalBaseByID[trackID] ?? 0
                        let minOwnerBase = owners.map { ownerID -> Int in
                            let perPeer = ownerID == peer.peerID
                                ? updatedPeerBase
                                : (persistedState.peerMetadata[ownerID]?.syncedPlayBaselineByTrackID[trackID] ?? 0)
                            return max(globalBase, perPeer)
                        }.min() ?? globalBase
                        if minOwnerBase > globalBase {
                            try await database.updatePlayCountSyncedBaseline(trackID: trackID, baseline: minOwnerBase)
                        }
                        let effectiveGlobal = max(globalBase, minOwnerBase)
                        for ownerID in owners {
                            if ownerID == peer.peerID {
                                if (meta.syncedPlayBaselineByTrackID[trackID] ?? 0) <= effectiveGlobal {
                                    meta.syncedPlayBaselineByTrackID.removeValue(forKey: trackID)
                                }
                            } else if (persistedState.peerMetadata[ownerID]?.syncedPlayBaselineByTrackID[trackID] ?? 0) <= effectiveGlobal {
                                persistedState.peerMetadata[ownerID]?.syncedPlayBaselineByTrackID.removeValue(forKey: trackID)
                            }
                        }
                    }
                }
            }
            if !batch.statChangeIDs.isEmpty {
                meta.acknowledgedStatChangeIDs.formUnion(batch.statChangeIDs)
                storeOutboundState(meta, forPeerID: peer.peerID)
                let allEvents = try await database.fetchPlayStatChanges(since: nil)
                var readyToClearIDs: [UUID] = []
                for ev in allEvents {
                    let owners = owningPeerIDs(forTrackID: ev.trackID, activePeerIDs: activePeerIDs)
                    let allAcked = !owners.isEmpty && owners.allSatisfy { ownerID in
                        ownerID == peer.peerID
                            ? meta.acknowledgedStatChangeIDs.contains(ev.id)
                            : (persistedState.peerMetadata[ownerID]?.acknowledgedStatChangeIDs.contains(ev.id) == true)
                    }
                    if allAcked {
                        readyToClearIDs.append(ev.id)
                    }
                }
                if !readyToClearIDs.isEmpty {
                    try await database.clearPlayStatChanges(ids: readyToClearIDs)
                }
                let remainingIDs = Set(allEvents.map(\.id)).subtracting(readyToClearIDs)
                meta.acknowledgedStatChangeIDs.formIntersection(remainingIDs)
                for otherID in activePeerIDs where otherID != peer.peerID {
                    persistedState.peerMetadata[otherID]?.acknowledgedStatChangeIDs.formIntersection(remainingIDs)
                }
            }
        }
        meta.latestNumberOnMac = max(meta.latestNumberOnMac ?? 0, ack.serverLatestSeq)
        if batch.upToOutSeq > 0 {
            peer.lastOutSeq = max(peer.lastOutSeq, batch.upToOutSeq)
            try await database.upsertSyncPeer(withNewestScope(peer))
        }
        if !meta.pendingOutboundQueue.isEmpty, meta.pendingOutboundQueue[0].payload.batchID == batch.payload.batchID {
            meta.pendingOutboundQueue.removeFirst()
        }
        meta.pendingOutboundBatch = nil
        meta.pendingOutboundBatchID = meta.pendingOutboundQueue.first?.payload.batchID
        if let studioUpdatedAt = batch.studioUpdatedAt {
            meta.lastSyncedStudioAppearanceAt = studioUpdatedAt
        }
        storeOutboundState(meta, forPeerID: peer.peerID)
        await savePersistedStateInBackground().value

        if !ack.alreadyApplied {
            let p = batch.payload
            let batchCount = p.playDeltas.count
                + p.ratingUpdates.count
                + p.lovedUpdates.count
                + p.playlistSnapshots.count
                + p.deletedManualPlaylistIDs.count
                + p.smartPlaylists.count
                + p.deletedSmartPlaylistIDs.count
                + p.tagEdits.count
                + (p.studioCustomisation == nil ? 0 : 1)
            stats.totalApplied += max(ack.appliedCount, batchCount)
            stats.playDeltas += p.playDeltas.count
            stats.ratingsAndLoves += p.ratingUpdates.count + p.lovedUpdates.count
            stats.tagEdits += p.tagEdits.count
            stats.playlists += p.playlistSnapshots.count + p.deletedManualPlaylistIDs.count + p.smartPlaylists.count + p.deletedSmartPlaylistIDs.count
            if p.studioCustomisation != nil { stats.studioSynced = true }
        }
    }

    /// Sends every queued outbound sub-batch sequentially, automatically splitting or dropping
    /// any oversized (>8 MiB) or unencodable batch so sync can never loop or wedge permanently.
    private func drainPendingOutboundQueue(
        session: SyncClientSession,
        peer: inout SyncPeerRecord,
        meta: inout MobilePeerSyncMetadata,
        stats: inout OutboundPushStats
    ) async throws {
        let wireMax = Int(SyncWireConstants.maxPayloadLength)

        // Migrate any legacy single-batch persistence slot into the chunk queue.
        // Preserve its original batchID unchanged whenever it already fits inside the 8 MiB wire ceiling
        // so an already-delivered-but-unACKed legacy batch deduplicates cleanly on the Mac.
        if let legacyBatch = meta.pendingOutboundBatch {
            let legacyBytes = Self.encodedPayloadByteCount(legacyBatch.payload)
            let migrated = legacyBytes <= wireMax
                ? [legacyBatch]
                : Self.splitOutboundBatch(legacyBatch)
            meta.pendingOutboundQueue.insert(contentsOf: migrated, at: 0)
            meta.pendingOutboundBatch = nil
            meta.pendingOutboundBatchID = meta.pendingOutboundQueue.first?.payload.batchID
            storeOutboundState(meta, forPeerID: peer.peerID)
            await savePersistedStateInBackground().value
        }

        while !meta.pendingOutboundQueue.isEmpty {
            try Task.checkCancellation()
            let head = meta.pendingOutboundQueue[0]
            let encodedCount = Self.encodedPayloadByteCount(head.payload)
            if encodedCount > wireMax {
                let resplit = Self.splitOutboundBatch(head, maxPayloadBytes: Self.maxOutboundBatchJSONBytes)
                let didShrink = resplit.count > 1
                    || (resplit.count == 1 && Self.encodedPayloadByteCount(resplit[0].payload) < encodedCount)
                if didShrink {
                    meta.pendingOutboundQueue.replaceSubrange(0...0, with: resplit)
                } else {
                    // Single unsplittable item still exceeds the 8 MiB SKS2 ceiling (or failed JSON encoding):
                    // drop it cleanly rather than spinning on the main actor or wedging future syncs.
                    meta.pendingOutboundQueue.removeFirst()
                    if head.upToOutSeq > 0 {
                        peer.lastOutSeq = max(peer.lastOutSeq, head.upToOutSeq)
                        try? await database.upsertSyncPeer(withNewestScope(peer))
                    }
                }
                meta.pendingOutboundBatchID = meta.pendingOutboundQueue.first?.payload.batchID
                storeOutboundState(meta, forPeerID: peer.peerID)
                await savePersistedStateInBackground().value
                continue
            }

            // Pre-validate outgoing frame encoding locally before transmission so a response-side
            // `SyncWireError.payloadTooLarge` from the Mac can never trigger outbound drop/resplit.
            do {
                _ = try SyncFrame.json(msgType: .mutationPush, body: head.payload)
            } catch SyncWireError.payloadTooLarge, SyncWireError.encodingFailed {
                meta.pendingOutboundQueue.removeFirst()
                if head.upToOutSeq > 0 {
                    peer.lastOutSeq = max(peer.lastOutSeq, head.upToOutSeq)
                    try? await database.upsertSyncPeer(withNewestScope(peer))
                }
                meta.pendingOutboundBatchID = meta.pendingOutboundQueue.first?.payload.batchID
                storeOutboundState(meta, forPeerID: peer.peerID)
                await savePersistedStateInBackground().value
                continue
            }

            let ack = try await session.pushMutations(head.payload)
            try await commitAcknowledgedOutboundBatch(
                head,
                ack: ack,
                peer: &peer,
                meta: &meta,
                stats: &stats
            )
        }
    }

    private func pushOutboundMutations(
        session: SyncClientSession,
        peer: inout SyncPeerRecord
    ) async throws -> OutboundPushStats {
        var stats = OutboundPushStats()
        var meta = persistedState.peerMetadata[peer.peerID] ?? MobilePeerSyncMetadata()

        // 0. If any prior outbound sub-batch never received its ACK, drain the exact persisted queue first
        // before building any new batch so retries never silently discard newer plays, ratings, or edits (H2).
        if meta.pendingOutboundBatch != nil || !meta.pendingOutboundQueue.isEmpty {
            try await drainPendingOutboundQueue(session: session, peer: &peer, meta: &meta, stats: &stats)
        }

        // Paginate through the entire local change_log beyond `peer.lastOutSeq` so >10k edits are never skipped.
        var changeEntries: [ChangeLogEntry] = []
        var cursor = peer.lastOutSeq
        let pageSize = 2000
        while true {
            try Task.checkCancellation()
            let page = try await database.fetchChangeLog(afterSeq: cursor, limit: pageSize)
            guard !page.isEmpty else { break }
            changeEntries.append(contentsOf: page)
            guard let pageLastSeq = page.last?.seq, pageLastSeq > cursor else { break }
            cursor = pageLastSeq
            if page.count < pageSize { break }
        }
        let scannedUpToSeq = max(peer.lastOutSeq, cursor)

        let activePeerIDs = await fetchActivePeerIDs(including: peer.peerID)
        let allStatChanges = try await database.fetchPlayStatChanges(since: nil)
        let statChanges = allStatChanges.filter { ev in
            !meta.acknowledgedStatChangeIDs.contains(ev.id)
                && owningPeerIDs(forTrackID: ev.trackID, activePeerIDs: activePeerIDs).contains(peer.peerID)
        }
        let tracksWithPlayDelta = try await database.fetchTracksWithPendingPlayCountDelta().filter { track in
            owningPeerIDs(forTrackID: track.id, activePeerIDs: activePeerIDs).contains(peer.peerID)
        }

        var skipDeltaByTrackID: [UUID: Int] = [:]
        var statChangeIDs: [UUID] = []
        var referencedTrackIDs = Set<UUID>()
        for ev in statChanges {
            statChangeIDs.append(ev.id)
            referencedTrackIDs.insert(ev.trackID)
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
            let effectiveBaseline = max(
                track.playCountSyncedBaseline,
                meta.syncedPlayBaselineByTrackID[track.id] ?? 0
            )
            let pDelta = max(0, track.playCount - effectiveBaseline)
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

        let ofDeletedSongs = SyncMergeEngine.unsentChanges(
            ofDeletedSongsIn: statChanges, besides: Set(tracksByID.keys), originDeviceID: localPeerID
        )
        playDeltas += ofDeletedSongs.plays

        // 2. Ratings, loved, tag/lyrics/artwork edits, and playlist creates/edits/deletes since lastOutSeq
        var ratingTrackIDs = Set<UUID>()
        var lovedTrackIDs = Set<UUID>()
        var tagEditTrackIDs = Set<UUID>()
        var changedManualPlaylistIDs = Set<UUID>()
        var deletedManualPlaylistIDs = Set<UUID>()
        var changedSmartPlaylistIDs = Set<UUID>()
        var deletedSmartPlaylistIDs = Set<UUID>()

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
                guard let id = UUID(uuidString: entry.entityID) else { continue }
                if entry.op == .delete {
                    changedManualPlaylistIDs.remove(id)
                    deletedManualPlaylistIDs.insert(id)
                } else {
                    deletedManualPlaylistIDs.remove(id)
                    changedManualPlaylistIDs.insert(id)
                }
            case .smartPlaylist:
                guard let id = UUID(uuidString: entry.entityID) else { continue }
                if entry.op == .delete {
                    changedSmartPlaylistIDs.remove(id)
                    deletedSmartPlaylistIDs.insert(id)
                } else {
                    deletedSmartPlaylistIDs.remove(id)
                    changedSmartPlaylistIDs.insert(id)
                }
            case .artwork:
                if let id = UUID(uuidString: entry.entityID) {
                    tagEditTrackIDs.insert(id)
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
        } + ofDeletedSongs.ratings

        let lovedUpdates: [SyncLovedUpdate] = lovedTrackIDs.compactMap { id in
            guard let t = tracksByID[id], let updatedAt = t.lovedUpdatedAt else { return nil }
            return SyncLovedUpdate(
                trackID: id,
                isLoved: t.isLoved,
                updatedAt: updatedAt,
                originDeviceID: localPeerID
            )
        }

        // Hydrate full lyrics blobs & deduplicated artwork bytes for edited tracks so lightweight rows
        // never wipe Mac lyrics, drop cover edits, or duplicate an album cover across 12 tracks.
        var tagEdits: [SyncTrackTagEdit] = []
        tagEdits.reserveCapacity(tagEditTrackIDs.count)
        var attachedArtworkHashes = Set<String>()
        for id in tagEditTrackIDs {
            guard let t = tracksByID[id], !t.userEditedFields.isEmpty else { continue }
            var plainLyrics = t.lyricsPlain
            var syncedLyrics = t.lyricsSyncedLRC
            if t.userEditedFields.contains(TrackMetadataField.lyrics.rawValue) {
                let hydrated = try await database.fetchLyrics(trackID: id)
                plainLyrics = hydrated.plain
                syncedLyrics = hydrated.syncedLRC
            }
            var artHash: String? = nil
            var artRemoved: Bool? = nil
            var artData: Data? = nil
            var artMime: String? = nil
            var artWidth: Int? = nil
            var artHeight: Int? = nil
            if t.userEditedFields.contains(TrackMetadataField.artwork.rawValue) {
                if let hash = t.artworkHash, !hash.isEmpty {
                    artHash = hash
                    artRemoved = false
                    let normalizedHash = hash.lowercased()
                    if !attachedArtworkHashes.contains(normalizedHash),
                       let cached = try? await database.fetchArtwork(hash: hash),
                       !cached.data.isEmpty, cached.data.count <= 2_500_000 {
                        artData = cached.data
                        artMime = cached.mimeType
                        artWidth = cached.width
                        artHeight = cached.height
                        attachedArtworkHashes.insert(normalizedHash)
                    }
                } else if !t.hasFrontCover {
                    // A song with a cover of unknown content says nothing, so the Mac keeps the one it has.
                    artRemoved = true
                }
            }
            var edit = SyncTrackTagEdit(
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
                lyricsPlain: plainLyrics,
                lyricsSyncedLRC: syncedLyrics,
                isCompilation: t.isCompilation,
                customFields: t.customFields,
                work: t.work,
                movement: t.movement,
                movementNumber: t.movementNumber,
                movementTotal: t.movementTotal,
                conductors: t.conductors,
                orchestra: t.orchestra,
                artworkHash: artHash,
                artworkRemoved: artRemoved,
                artworkData: artData,
                artworkMimeType: artMime,
                artworkWidth: artWidth,
                artworkHeight: artHeight
            )
            edit.earlierFieldDates = try await database.fetchEarlierTagEditDates(of: t, originDeviceID: localPeerID)
            tagEdits.append(edit)
        }

        var playlistSnapshots: [SyncPlaylistSnapshot] = []
        for pid in changedManualPlaylistIDs {
            if let playlist = try await database.fetchManualPlaylist(id: pid) {
                let snapshot = try await buildUpdatedPlaylistSnapshot(for: playlist)
                persistedState.playlistSnapshots[pid] = snapshot
                playlistSnapshots.append(snapshot)
            }
        }
        // After pairing again the whole change log counts as new. A playlist that was deleted here long ago and came back
        // from the Mac since then is not deleted.
        let manualPlaylistsHere = Set(try await database.fetchManualPlaylists(ids: Array(deletedManualPlaylistIDs)).map(\.id))
        let deletedManualList = Array(deletedManualPlaylistIDs.subtracting(manualPlaylistsHere))
        for deletedID in deletedManualList {
            persistedState.playlistSnapshots.removeValue(forKey: deletedID)
        }

        var smartPlaylistsToPush: [SmartPlaylist] = []
        for spid in changedSmartPlaylistIDs {
            if let sp = try await database.fetchSmartPlaylist(id: spid) {
                smartPlaylistsToPush.append(sp)
            }
        }
        var deletedSmartList: [UUID] = []
        for deletedID in deletedSmartPlaylistIDs where try await database.fetchSmartPlaylist(id: deletedID) == nil {
            deletedSmartList.append(deletedID)
        }

        let outboundStudio: SyncedStudioCustomisation? = await {
            let candidate: SyncedStudioCustomisation?
            if let provider = studioCustomisationProvider {
                candidate = await provider()
            } else {
                candidate = loadLocalStudioCustomisation()
            }
            guard let candidate else { return nil }
            let lastSynced = meta.lastSyncedStudioAppearanceAt
            // The date loses its last digits when it is saved, and the look was sent again after every third start.
            if let lastSynced, candidate.updatedAt.timeIntervalSince(lastSynced) < 0.001 {
                return nil
            }
            return candidate
        }()

        let totalMutations = playDeltas.count
            + ratingUpdates.count
            + lovedUpdates.count
            + playlistSnapshots.count
            + deletedManualList.count
            + smartPlaylistsToPush.count
            + deletedSmartList.count
            + tagEdits.count
            + (outboundStudio == nil ? 0 : 1)
        guard totalMutations > 0 else {
            peer.lastOutSeq = max(peer.lastOutSeq, scannedUpToSeq)
            return stats
        }

        // Split into byte-bounded sub-batches (<= 5.5 MB JSON each) and persist the queue before sending
        // so retries after disconnect resend identical chunks unchanged and never exceed the 8 MiB SKS2 frame cap.
        let batchID = UUID()
        let push = SyncMutationPushMessage(
            batchID: batchID,
            originDeviceID: localPeerID,
            playDeltas: playDeltas,
            ratingUpdates: ratingUpdates,
            lovedUpdates: lovedUpdates,
            playlistSnapshots: playlistSnapshots,
            tagEdits: tagEdits,
            studioCustomisation: outboundStudio,
            deletedManualPlaylistIDs: deletedManualList,
            smartPlaylists: smartPlaylistsToPush,
            deletedSmartPlaylistIDs: deletedSmartList
        )
        let fullBatch = MobilePendingOutboundBatch(
            payload: push,
            pushedBaselineByTrackID: pushedBaselineByTrackID,
            statChangeIDs: statChangeIDs,
            upToOutSeq: scannedUpToSeq,
            studioUpdatedAt: outboundStudio?.updatedAt
        )
        let subBatches = Self.splitOutboundBatch(fullBatch)
        meta.pendingOutboundBatch = nil
        meta.pendingOutboundQueue = subBatches
        meta.pendingOutboundBatchID = subBatches.first?.payload.batchID
        storeOutboundState(meta, forPeerID: peer.peerID)
        // On disk before it is sent: after a crash the same batch goes out again, and the Mac counts its plays once.
        await savePersistedStateInBackground().value

        try await drainPendingOutboundQueue(session: session, peer: &peer, meta: &meta, stats: &stats)
        return stats
    }

    private struct RemotePullOutcome {
        let entriesCount: Int
        let latestServerSeq: Int64
        /// The change with that number, when it was part of the answer.
        let latestChange: MacChange?
        /// Songs that are here already and got new tags, ratings or covers.
        let updatedTracks: [Track]
        var metadataUpdatedCount: Int { updatedTracks.count }
        let tracksNeedingAudioOrCommit: [Track]
        /// Songs whose full record arrived, or that the Mac removed.
        let replacedOrRemovedTrackIDs: Set<UUID>
        /// Every song named in the change log, including rating-only changes.
        let mentionedTrackIDs: Set<UUID>
        let newlyQueuedDeletionCount: Int
        let playlistsChangedCount: Int
        let studioApplied: Bool
    }

    /// The Mac numbers its changes. After an older backup was restored there, its numbers are lower than the one this
    /// device remembers, and asking for later ones would bring nothing for a long time. Then everything is asked for again.
    nonisolated static func firstChangeToAskFor(known: Int64, latestOnMac: Int64) -> Int64 {
        latestOnMac > 0 && latestOnMac < known ? 0 : known
    }

    /// After an older backup was restored, the Mac may have counted past the number this device remembers. The change with
    /// that number is another one then, and everything has to be asked for again.
    private func macHasAnotherPast(session: SyncClientSession, peer: SyncPeerRecord) async throws -> Bool {
        let known = peer.lastInSeq
        // Asking for what comes after change 0 would bring the whole library.
        guard known > 1 else { return false }
        let answer = try await session.fetchChangeLog(afterSeq: known - 1, limit: 1)
        guard let entry = answer.entries.first, entry.seq == known else { return false }
        if let last = persistedState.peerMetadata[peer.peerID]?.lastChange, last.number == known {
            return last.isContradicted(by: entry)
        }
        // State of an older version, which only kept the number.
        persistedState.peerMetadata[peer.peerID]?.lastChange = MacChange(entry)
        return false
    }

    /// The songs that are gone from the Mac after all these changes. One that was removed there and came back with Undo
    /// is on the Mac again, and this device must not offer to delete it.
    nonisolated static func removedSongs(in entries: [ChangeLogEntry], listedByMac: Set<UUID>) -> Set<UUID> {
        var removed = Set<UUID>()
        for entry in entries where entry.entityType == .track {
            guard let id = UUID(uuidString: entry.entityID) else { continue }
            if entry.op == .delete {
                removed.insert(id)
            } else if listedByMac.contains(id) {
                removed.remove(id)
            }
        }
        return removed
    }

    private func pullRemoteChanges(
        session: SyncClientSession,
        peer: inout SyncPeerRecord,
        forceFullCatalogSync: Bool = false,
        includeFullScope: Bool = false
    ) async throws -> RemotePullOutcome {
        var cursor: Int64 = forceFullCatalogSync ? 0 : peer.lastInSeq
        var highestSeq = peer.lastInSeq
        var allEntries: [ChangeLogEntry] = []
        var remoteTracksByID: [UUID: Track] = [:]
        var remoteManualPlaylistsByID: [UUID: ManualPlaylist] = [:]
        var remotePlaylistSnapshotsByID: [UUID: SyncPlaylistSnapshot] = [:]
        var requestFullScope = includeFullScope
        var mayNeedFullScope = !includeFullScope && !forceFullCatalogSync && !peer.scope.syncEntireLibrary
        var remoteSmartPlaylistsByID: [UUID: SmartPlaylist] = [:]
        var latestRemoteStudio: SyncedStudioCustomisation?
        var leftOutByLimit = Set<UUID>()

        while true {
            try Task.checkCancellation()
            let resp = try await session.fetchChangeLog(afterSeq: cursor, limit: 2000, fullSnapshot: requestFullScope)
            requestFullScope = false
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
            leftOutByLimit.subtract(resp.tracks.lazy.map(\.id))
            leftOutByLimit.formUnion(resp.leftOutByLimit)
            for mp in resp.manualPlaylists {
                remoteManualPlaylistsByID[mp.id] = mp
            }
            for snapshot in resp.playlistSnapshots {
                remotePlaylistSnapshotsByID[snapshot.playlistID] = snapshot
            }
            for sp in resp.smartPlaylists {
                remoteSmartPlaylistsByID[sp.id] = sp
            }

            if resp.hasMore {
                let pageLast = resp.entries.last?.seq ?? cursor
                highestSeq = max(highestSeq, pageLast)
                guard pageLast > cursor else { break }
                cursor = pageLast
            } else {
                highestSeq = max(highestSeq, max(resp.entries.last?.seq ?? cursor, resp.latestSeq))
                // A song put in a synced playlist has not changed itself, so the change log does not send it.
                if mayNeedFullScope {
                    mayNeedFullScope = false
                    if try await playlistsNeedMoreSongs(
                        manual: Array(remoteManualPlaylistsByID.values), smart: Array(remoteSmartPlaylistsByID.values),
                        arriving: Set(remoteTracksByID.keys)
                    ) {
                        requestFullScope = true
                        cursor = highestSeq
                        continue
                    }
                }
                break
            }
        }

        // Targeted lookup of only affected track IDs instead of loading all 50,000 tracks (E-P1-3).
        var targetIDs = Set(remoteTracksByID.keys)
        for entry in allEntries where entry.entityType == .track {
            if let trackID = UUID(uuidString: entry.entityID) {
                targetIDs.insert(trackID)
            }
        }
        let localTracks = targetIDs.isEmpty ? [] : try await database.fetchTracks(ids: Array(targetIDs))
        var localTracksByID = SongTable(localTracks)
        // Tags edited here after this sync sent its changes and before the songs were read. Asked after reading them, so that none is missed.
        let unsentTagEditIDs = targetIDs.isEmpty ? [] : Set(
            try await database.fetchChangeLog(afterSeq: peer.lastOutSeq)
                .filter { $0.entityType == .track && $0.op == .tagEdit && ($0.originDeviceID == "local" || $0.originDeviceID == localPeerID) }
                .compactMap { UUID(uuidString: $0.entityID) }
        )

        var metadataUpdatesToUpsert: [Track] = []
        var tracksNeedingTransfer: [Track] = []
        var deletedCandidateIDs = Set<UUID>()

        // If any track previously marked for removal returned to Mac scope, unqueue its deletion prompt.
        let presentRemoteIDs = Set(remoteTracksByID.keys)
        // Such a song, or one that was removed on the Mac and came back in this very list.
        let backOnMac = Set(pendingDeletions.map(\.trackID))
            .union(allEntries.lazy.filter { $0.entityType == .track && $0.op == .delete }.compactMap { UUID(uuidString: $0.entityID) })
            .intersection(presentRemoteIDs)
        // The Mac has taken all edits from here, so where it has a later one of the same field, that one counts. While a song
        // was removed there, it took none.
        var earlierFieldDates: [UUID: [String: Date]] = [:]
        for local in localTracks where !local.userEditedFields.isEmpty {
            guard !unsentTagEditIDs.contains(local.id), !backOnMac.contains(local.id),
                  let mine = local.tagsUpdatedAt, let theirs = remoteTracksByID[local.id]?.tagsUpdatedAt, theirs < mine else { continue }
            earlierFieldDates[local.id] = try await database.fetchEarlierTagEditDates(of: local, originDeviceID: localPeerID)
        }
        if !presentRemoteIDs.isEmpty && pendingDeletions.contains(where: { presentRemoteIDs.contains($0.trackID) }) {
            pendingDeletions.removeAll { presentRemoteIDs.contains($0.trackID) }
            persistedState.pendingDeletions = pendingDeletions
            savePersistedStateInBackground()
        }

        // 1. Reconcile full track records returned by Mac.
        let activePeerIDs = await fetchActivePeerIDs(including: peer.peerID)
        let localPresentRemoteIDs = presentRemoteIDs.intersection(localTracksByID.ids)
        if !localPresentRemoteIDs.isEmpty {
            persistedState.peerMetadata[peer.peerID, default: MobilePeerSyncMetadata()]
                .syncedTrackIDs.formUnion(localPresentRemoteIDs)
        }
        var sharedTrackIDs = Set<UUID>()
        if activePeerIDs.count > 1 {
            for id in localPresentRemoteIDs where owningPeerIDs(forTrackID: id, activePeerIDs: activePeerIDs).count > 1 {
                sharedTrackIDs.insert(id)
            }
        }
        let peerPlayBaselines = persistedState.peerMetadata[peer.peerID]?.syncedPlayBaselineByTrackID ?? [:]
        let removedHere = persistedState.peerMetadata[peer.peerID]?.removedOnDeviceTrackIDs ?? []
        // The first sync brings every song, and a table of 50,000 of them takes 170 MB. Only their IDs are asked for below.
        let remoteTracks = Array(remoteTracksByID.values)
        remoteTracksByID.removeAll()
        let sorted = await Self.sortRemoteTracks(
            remoteTracks, localTracksByID: localTracksByID,
            // A song that was played on the Mac but has no room here only gets in when the Mac chooses it.
            removedHere: removedHere.union(leftOutByLimit),
            preferAAC256: peer.scope.saveSpaceTranscodeAAC256, remoteOrigin: peer.peerID, localPeerID: localPeerID,
            sharedTrackIDs: sharedTrackIDs, peerPlayBaselines: peerPlayBaselines, unsentTagEditIDs: unsentTagEditIDs,
            earlierFieldDates: earlierFieldDates
        )
        let isMacPutBack = peer.lastInSeq == 0 && persistedState.peerMetadata[peer.peerID]?.lastChange != nil
        if isMacPutBack || !backOnMac.isEmpty {
            let songs = isMacPutBack ? remoteTracks : remoteTracks.filter { backOnMac.contains($0.id) }
            try await queuePlaysLostByMac(
                peer.peerID, macTracks: songs, songsHere: localTracksByID, baselines: peerPlayBaselines, shared: sharedTrackIDs
            )
            if !isMacPutBack { try await noteEditsLostByMac(macTracks: songs, songsHere: localTracksByID) }
        }
        metadataUpdatesToUpsert = sorted.metadataOnly
        tracksNeedingTransfer = sorted.needingTransfer
        for merged in sorted.metadataOnly { localTracksByID[merged.id] = merged }
        try Task.checkCancellation()

        try await putBackIntoPlaylists(
            Set(tracksNeedingTransfer.map(\.id)).subtracting(localTracksByID.ids), originDeviceID: peer.peerID
        )

        // 2. Apply compact change_log entries (e.g., 1 rating change in 50k tracks, or deletions).
        for entry in allEntries where entry.entityType == .track {
            guard let trackID = UUID(uuidString: entry.entityID) else { continue }
            switch entry.op {
            case .delete:
                break // Below, where the whole list is known.

            case .rating:
                guard !presentRemoteIDs.contains(trackID), var local = localTracksByID[trackID] else { continue }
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
                guard !presentRemoteIDs.contains(trackID), var local = localTracksByID[trackID] else { continue }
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

        deletedCandidateIDs = Self.removedSongs(in: allEntries, listedByMac: presentRemoteIDs)
            .filter { localTracksByID.contains($0) }

        // Batch upsert metadata-only updates cleanly tagged with the Mac's origin so outbound sync never re-pushes them.
        if !metadataUpdatesToUpsert.isEmpty {
            var uniqueByID: [UUID: Track] = [:]
            for t in metadataUpdatesToUpsert { uniqueByID[t.id] = t }
            // The songs were read before every file was looked at. What was played or changed here since then stays.
            try await database.upsertPulledTracks(
                Array(uniqueByID.values), readAs: localTracks, originDeviceID: peer.peerID
            )
            if !sorted.updatedPeerPlayBaselines.isEmpty {
                // Only once the counts are saved, and then at once. Otherwise a sync that breaks off here would lose these
                // plays, or send them back to the Mac they came from.
                for (trackID, base) in sorted.updatedPeerPlayBaselines {
                    persistedState.peerMetadata[peer.peerID, default: MobilePeerSyncMetadata()]
                        .syncedPlayBaselineByTrackID[trackID] = base
                }
                savePersistedState()
            }
        }

        // 3. Evaluate deletions strictly under zero-silent-delete rules.
        var newlyQueuedCount = 0
        if !deletedCandidateIDs.isEmpty {
            let localIDs = Set(localTracksByID.ids)
            let remotePresent = localIDs.subtracting(deletedCandidateIDs)
            let decision = SyncMergeEngine.evaluateDeletions(
                localTrackIDs: localIDs,
                remotePresentTrackIDs: remotePresent,
                explicitlyConsentedDeletions: []
            )

            let existingPendingIDs = Set(pendingDeletions.map(\.trackID))
            for protectedID in decision.protectedFromSilentDelete where !existingPendingIDs.contains(protectedID) {
                guard let track = localTracksByID[protectedID] else { continue }
                // The listener's own file, from before pairing. It would go with this row, the only one that still has it.
                if !Self.hasFileOfASync(track) {
                    let rows = try await database.fetchTracks(filePath: track.filePath)
                    if rows.count < 2 { continue }
                }
                pendingDeletions.append(MobilePendingDeletion(
                    trackID: track.id,
                    title: track.displayTitle,
                    artist: track.artistDisplay,
                    album: track.album,
                    fileSizeBytes: track.fileSize,
                    reason: String(localized: "No longer selected for this device")
                ))
                newlyQueuedCount += 1
            }
            if newlyQueuedCount > 0 {
                persistedState.pendingDeletions = pendingDeletions
                savePersistedStateInBackground()
            }
        }

        if includeFullScope, persistedState.peerMetadata[peer.peerID]?.looksForUnchosenSongs == true {
            persistedState.peerMetadata[peer.peerID]?.looksForUnchosenSongs = false
            // A Mac that did not send its whole list says nothing about the songs that are missing in it.
            if presentRemoteIDs.subtracting(leftOutByLimit).count >= matchedTrackCount {
                let offered = try await offerUnchosenSongs(
                    of: peer, listedByMac: presentRemoteIDs, playlists: Array(remoteManualPlaylistsByID.values),
                    activePeerIDs: activePeerIDs
                )
                newlyQueuedCount += offered
            }
        }

        // 4. Merge manual playlists via SyncMergeEngine.mergePlaylist & apply remote manual playlist deletes.
        var playlistsChangedCount = 0
        var remoteDeletedManualIDs = Set<UUID>()
        var remoteDeletedSmartIDs = Set<UUID>()
        for entry in allEntries {
            guard let id = UUID(uuidString: entry.entityID) else { continue }
            switch entry.entityType {
            case .manualPlaylist:
                if entry.op == .delete {
                    remoteDeletedManualIDs.insert(id)
                } else {
                    remoteDeletedManualIDs.remove(id)
                }
            case .smartPlaylist:
                if entry.op == .delete {
                    remoteDeletedSmartIDs.insert(id)
                } else {
                    remoteDeletedSmartIDs.remove(id)
                }
            default:
                break
            }
        }

        for var remotePlaylist in remoteManualPlaylistsByID.values {
            remotePlaylist.folderID = nil // The database refuses a playlist in a folder of the Mac, which is not known here.
            remoteDeletedManualIDs.remove(remotePlaylist.id)
            let remoteSnapshot = remotePlaylistSnapshotsByID[remotePlaylist.id]
                ?? makeSnapshot(from: remotePlaylist, originDeviceID: peer.peerID)
            var here = try await database.fetchManualPlaylist(id: remotePlaylist.id)
            if here != nil {
                // Songs added, moved or taken out on this device while this was worked out must stay as they are now.
                while let localPlaylist = here {
                    try Task.checkCancellation()
                    let localSnapshot = try await buildUpdatedPlaylistSnapshot(for: localPlaylist)
                    let mergedSnapshot = SyncMergeEngine.mergePlaylist(local: localSnapshot, remote: remoteSnapshot)
                    let mergedManual = mergedSnapshot.toManualPlaylist(dateCreated: localPlaylist.dateCreated)
                    if try await database.saveMergedPlaylist(mergedManual, over: localPlaylist, from: peer.peerID) {
                        persistedState.playlistSnapshots[remotePlaylist.id] = mergedSnapshot
                        break
                    }
                    here = try await database.fetchManualPlaylist(id: remotePlaylist.id)
                }
            } else {
                persistedState.playlistSnapshots[remotePlaylist.id] = remoteSnapshot
                try await database.upsertManualPlaylist(remotePlaylist, originDeviceID: peer.peerID)
            }
            playlistsChangedCount += 1
        }
        let pushedOutSeq = peer.lastOutSeq
        for deletedID in remoteDeletedManualIDs {
            if try await database.deleteManualPlaylistIfNoLocalEdits(
                id: deletedID,
                afterChangeLogSeq: pushedOutSeq,
                localPeerID: localPeerID,
                originDeviceID: peer.peerID
            ) {
                persistedState.playlistSnapshots.removeValue(forKey: deletedID)
                playlistsChangedCount += 1
            }
        }

        // The rest of a sync can take minutes. If iOS ends the app meanwhile, the playlists above would have entries that
        // nobody remembers, and the next sync would take every song as added here.
        if playlistsChangedCount > 0 { savePersistedState() }

        // 5. Upsert smart playlists (atomic LWW by dateModified) & apply remote smart playlist deletes.
        for var remoteSmart in remoteSmartPlaylistsByID.values {
            remoteSmart.folderID = nil
            remoteDeletedSmartIDs.remove(remoteSmart.id)
            if try await database.upsertSmartPlaylistUnlessOlder(remoteSmart, originDeviceID: peer.peerID) {
                playlistsChangedCount += 1
            }
        }
        for deletedSmartID in remoteDeletedSmartIDs {
            if try await database.deleteSmartPlaylistIfNoLocalEdits(
                id: deletedSmartID,
                afterChangeLogSeq: pushedOutSeq,
                localPeerID: localPeerID,
                originDeviceID: peer.peerID
            ) {
                playlistsChangedCount += 1
            }
        }

        // 6. Apply incoming Mac Studio Customisation if newer than local iOS/iPadOS edits.
        var studioApplied = false
        if let remoteStudio = latestRemoteStudio {
            await applyIncomingStudioCustomisation(remoteStudio, peerID: peer.peerID)
            studioApplied = true
        }

        return RemotePullOutcome(
            entriesCount: allEntries.count,
            latestServerSeq: highestSeq,
            latestChange: allEntries.last(where: { $0.seq == highestSeq }).map(MacChange.init),
            updatedTracks: metadataUpdatesToUpsert,
            tracksNeedingAudioOrCommit: tracksNeedingTransfer,
            replacedOrRemovedTrackIDs: presentRemoteIDs.union(
                allEntries.lazy.filter { $0.entityType == .track && $0.op == .delete }.compactMap { UUID(uuidString: $0.entityID) }
            ),
            mentionedTrackIDs: targetIDs,
            newlyQueuedDeletionCount: newlyQueuedCount,
            playlistsChangedCount: playlistsChangedCount,
            studioApplied: studioApplied
        )
    }

    /// Less music was chosen than before. Asks whether the copies of the other songs may leave this device.
    private func offerUnchosenSongs(
        of peer: SyncPeerRecord, listedByMac: Set<UUID>, playlists: [ManualPlaylist], activePeerIDs: Set<String>
    ) async throws -> Int {
        let asked = Set(pendingDeletions.map(\.trackID))
        let missing = (persistedState.peerMetadata[peer.peerID]?.syncedTrackIDs ?? [])
            .subtracting(listedByMac)
            .subtracting(asked)
            .filter { owningPeerIDs(forTrackID: $0, activePeerIDs: activePeerIDs) == [peer.peerID] }
        guard !missing.isEmpty else { return 0 }
        let songs = try await database.fetchTracks(ids: Array(missing))
        let allPlaylists = try await database.fetchManualPlaylists() + playlists
        let scope = peer.scope
        let chosenPlaylists = allPlaylists.filter { scope.manualPlaylistIDs.contains($0.id) }
        let inPlaylists = Set(chosenPlaylists.flatMap(\.trackIDs))
        let musicFolder = scheduler.musicDirectoryURL
        let unchosen = await Task.detached(priority: .userInitiated) {
            Self.unchosenSongs(
                in: songs, scope: scope, inChosenPlaylists: inPlaylists, musicFolder: musicFolder
            )
        }.value
        for song in unchosen {
            pendingDeletions.append(MobilePendingDeletion(
                trackID: song.id, title: song.displayTitle, artist: song.artistDisplay, album: song.album,
                fileSizeBytes: song.fileSize
            ))
        }
        guard !unchosen.isEmpty else { return 0 }
        persistedState.pendingDeletions = pendingDeletions
        savePersistedStateInBackground()
        return unchosen.count
    }

    /// A sync names its files after their content. A file that was put on this device in another way has another name.
    nonisolated static func hasFileOfASync(_ song: Track) -> Bool {
        let name = URL(fileURLWithPath: song.filePath).deletingPathExtension().lastPathComponent
        if name.hasSuffix("-aac256") || name == song.contentSHA256 { return true }
        // The content can have changed since, for example by tags that were written into the file.
        return name.count == 64 && name.allSatisfy { $0.isHexDigit }
    }

    /// Of `songs`, which the Mac no longer lists, those that a sync brought here and that are not chosen any more. A song
    /// that is still chosen can be missing because its drive is not connected to the Mac. Files that were on this device
    /// before have other names, and a sync with the same music uses them: they are never offered.
    nonisolated static func unchosenSongs(
        in songs: [Track], scope: SyncScopeConfiguration, inChosenPlaylists: Set<UUID>, musicFolder: URL
    ) -> [Track] {
        guard !scope.syncEntireLibrary else { return [] }
        let hasLists = !scope.smartPlaylistIDs.isEmpty || (scope.includeMostPlayedCount ?? 0) > 0
            || (scope.includeRecentlyAddedCount ?? 0) > 0
        // Nobody here knows what belongs to these lists. A song of theirs can be missing because its drive is not connected.
        if hasLists { return [] }
        let folder = musicFolder.standardizedFileURL.path
        return songs.filter { song in
            let file = URL(fileURLWithPath: song.filePath).standardizedFileURL
            guard file.deletingLastPathComponent().path == folder else { return false }
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasSuffix("-aac256") || name == song.contentSHA256 else { return false }
            return !scope.includes(track: song, manualPlaylistTrackIDs: inChosenPlaylists)
        }
    }

    /// Songs that were on this device before pairing and that the Mac has too become one. What was done with them here goes to the
    /// Mac with the next sync. One that is in the queue of the player waits for a later sync.
    private func joinOwnCopies(from peerID: String) async -> Bool {
        guard let inPlayer = songsOfPlayer?() else { return false }
        // Removed on the Mac, and the answer is still open. Joined now, the answer would take the listener's own file.
        let asked = Set(pendingDeletions.map(\.trackID))
        let fromMac = persistedState.peerMetadata[peerID]?.syncedTrackIDs ?? []
        var ofRemovedMacs = Set<UUID>()
        for mac in (persistedState.removedMacs ?? [:]).values { ofRemovedMacs.formUnion(mac.trackIDs ?? []) }
        guard let found = try? await database.ownCopiesOfMacSongs(from: peerID) else { return false }
        let pairs = found.filter { own, macs in
            fromMac.contains(macs) && !fromMac.contains(own) && !ofRemovedMacs.contains(own) && !inPlayer.contains(own)
                && !asked.contains(macs)
        }
        guard !pairs.isEmpty else { return false }
        // First the entries of the playlists, on the disk too: when the app ends in between, the next sync corrects them, but not
        // entries of songs that are gone.
        for (id, snapshot) in persistedState.playlistSnapshots where snapshot.entries.contains(where: { pairs[$0.trackID] != nil }) {
            persistedState.playlistSnapshots[id] = snapshot.replacingSongs(pairs, originDeviceID: localPeerID)
        }
        await savePersistedStateInBackground().value
        let gone = (try? await database.joinOwnCopies(pairs, from: peerID)) ?? []
        return !gone.isEmpty
    }

    /// While a song was removed on the Mac, it did not take changes to it from here. When Undo brings it back there, those
    /// that are newer go to it once more.
    private func noteEditsLostByMac(macTracks: [Track], songsHere: SongTable) async throws {
        func isNewer(_ date: Date?, than other: Date?) -> Bool { date.map { $0.timeIntervalSince(other ?? .distantPast) > 0.001 } ?? false }
        for remote in macTracks {
            guard let local = songsHere[remote.id] else { continue }
            var changes: [(op: ChangeLogOperation, at: Date)] = []
            if isNewer(local.ratingUpdatedAt, than: remote.ratingUpdatedAt), let at = local.ratingUpdatedAt { changes.append((.rating, at)) }
            if isNewer(local.lovedUpdatedAt, than: remote.lovedUpdatedAt), let at = local.lovedUpdatedAt { changes.append((.loved, at)) }
            if !local.userEditedFields.isEmpty, isNewer(local.tagsUpdatedAt, than: remote.tagsUpdatedAt), let at = local.tagsUpdatedAt {
                changes.append((.tagEdit, at))
            }
            for change in changes {
                try await database.appendChangeLog(entityType: .track, entityID: local.id.uuidString, op: change.op, updatedAt: change.at)
            }
        }
    }

    /// A Mac with an older backup, or a song that was removed there for a while, lost plays and skips that were counted
    /// before. What the Mac knew is remembered here, so the difference goes back to it, like plays on this device.
    private func queuePlaysLostByMac(
        _ peerID: String, macTracks: [Track], songsHere: SongTable, baselines: [UUID: Int], shared: Set<UUID>
    ) async throws {
        var unsentSkips: [UUID: Int] = [:]
        let sent = persistedState.peerMetadata[peerID]?.acknowledgedStatChangeIDs ?? []
        for event in try await database.fetchPlayStatChanges(since: nil) where !sent.contains(event.id) {
            unsentSkips[event.trackID, default: 0] += max(0, event.skipCountDelta)
        }
        let lost = macTracks.compactMap { remote -> SyncPlayCountDelta? in
            guard let local = songsHere[remote.id] else { return nil }
            let plays = max(local.playCountSyncedBaseline, baselines[remote.id] ?? 0) - remote.playCount
            // Two Macs with the same song each have their own number of skips.
            let skips = shared.contains(remote.id) ? 0 : local.skipCount - (unsentSkips[remote.id] ?? 0) - remote.skipCount
            guard plays > 0 || skips > 0 else { return nil }
            return SyncPlayCountDelta(
                trackID: remote.id, playCountDelta: max(0, plays), skipCountDelta: max(0, skips), lastPlayed: local.lastPlayed
            )
        }
        guard !lost.isEmpty else { return }
        let batch = MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: localPeerID, playDeltas: lost),
            pushedBaselineByTrackID: [:], statChangeIDs: [], upToOutSeq: 0, studioUpdatedAt: nil
        )
        persistedState.peerMetadata[peerID]?.pendingOutboundQueue += Self.splitOutboundBatch(batch)
        // On disk before it is sent, so that the Mac counts it once.
        await savePersistedStateInBackground().value
    }

    /// Songs that were deleted here and come again take their places in the playlists again, before they arrive. Once they
    /// are here, a playlist without them would mean that the user has taken them out, on the Mac too.
    private func putBackIntoPlaylists(_ returning: Set<UUID>, originDeviceID: String) async throws {
        guard !returning.isEmpty else { return }
        for snapshot in Array(persistedState.playlistSnapshots.values) where !returning.isDisjoint(with: snapshot.liveTrackIDs) {
            var here = try await database.fetchManualPlaylist(id: snapshot.playlistID)
            while let localPlaylist = here {
                try Task.checkCancellation()
                let whole = try await buildUpdatedPlaylistSnapshot(for: localPlaylist).liveTrackIDs
                guard whole != localPlaylist.trackIDs else { break }
                var updated = localPlaylist
                updated.trackIDs = whole
                if try await database.saveMergedPlaylist(updated, over: localPlaylist, from: originDeviceID) {
                    break
                }
                here = try await database.fetchManualPlaylist(id: snapshot.playlistID)
            }
        }
    }

    /// True when a changed playlist names songs that are neither here nor on their way, or has new rules.
    private func playlistsNeedMoreSongs(
        manual: [ManualPlaylist], smart: [SmartPlaylist], arriving: Set<UUID>
    ) async throws -> Bool {
        for playlist in smart {
            guard let local = try await database.fetchSmartPlaylist(id: playlist.id),
                  local.dateModified >= playlist.dateModified else { return true }
        }
        let needed = Set(manual.flatMap(\.trackIDs)).subtracting(arriving)
        guard !needed.isEmpty else { return false }
        return try await database.fetchTracks(ids: Array(needed)).count < needed.count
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
                } else if incoming.artworkFrame == nil {
                    current.artworkFrame = matched.artworkFrame
                }
                if let widgetSkin = override?.widgetSkin {
                    current.widgetSkin = widgetSkin
                    if !widgetSkin.isStudioPass {
                        current.lastFreeWidgetSkin = widgetSkin
                    }
                } else if incoming.widgetSkin == nil {
                    current.widgetSkin = matched.widgetSkin
                    if !matched.widgetSkin.isStudioPass {
                        current.lastFreeWidgetSkin = matched.widgetSkin
                    }
                }
                if let seekbar = override?.seekbarStyle {
                    current.timeline = seekbar
                    if !seekbar.isStudioPass {
                        current.lastFreeTimeline = seekbar
                    }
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

    /// Splits the Mac's songs into those that only need their tags updated here and those whose file is missing.
    /// Looks at every file once, so it runs away from the main thread.
    nonisolated private static func sortRemoteTracks(
        _ remoteTracks: [Track], localTracksByID: SongTable, removedHere: Set<UUID>,
        preferAAC256: Bool, remoteOrigin: String, localPeerID: String,
        sharedTrackIDs: Set<UUID> = [], peerPlayBaselines: [UUID: Int] = [:], unsentTagEditIDs: Set<UUID> = [],
        earlierFieldDates: [UUID: [String: Date]] = [:]
    ) async -> (metadataOnly: [Track], needingTransfer: [Track], updatedPeerPlayBaselines: [UUID: Int]) {
        let fm = FileManager.default
        var metadataOnly: [Track] = []
        var needingTransfer: [Track] = []
        var updatedPeerPlayBaselines: [UUID: Int] = [:]
        for remoteTrack in remoteTracks {
            if removedHere.contains(remoteTrack.id), !localTracksByID.contains(remoteTrack.id) { continue }
            guard SupportedMobileFormats.isSupported(format: remoteTrack.format) else {
                needingTransfer.append(remoteTrack) // Tracked as skipped unsupported in plan
                continue
            }

            if let local = localTracksByID[remoteTrack.id] {
                let isShared = sharedTrackIDs.contains(local.id)
                let peerBase = max(local.playCountSyncedBaseline, peerPlayBaselines[local.id] ?? 0)
                var localForMerge = local
                if isShared || peerBase > local.playCountSyncedBaseline {
                    localForMerge.playCountSyncedBaseline = peerBase
                }
                var merged = SyncMergeEngine.mergePulledTrack(
                    local: localForMerge, localPeerID: localPeerID, remote: remoteTrack, remoteOrigin: remoteOrigin,
                    hasUnsentTagEdit: unsentTagEditIDs.contains(local.id), earlierFieldDates: earlierFieldDates[local.id] ?? [:]
                )
                if isShared {
                    updatedPeerPlayBaselines[local.id] = max(peerBase, merged.playCountSyncedBaseline)
                    // Keep the global baseline at the lower cross-Mac watermark so other owning Macs still push/pull deltas.
                    merged.playCountSyncedBaseline = local.playCountSyncedBaseline
                }
                let remoteSHA = (remoteTrack.contentSHA256?.isEmpty == false ? remoteTrack.contentSHA256 : remoteTrack.fileHash)
                let localSHA = (local.contentSHA256?.isEmpty == false ? local.contentSHA256 : local.fileHash)
                let transcodeMatches = MobileSyncScheduler.localFileMatchesTranscodePreference(
                    filePath: local.filePath,
                    sourceTrack: remoteTrack,
                    preferAAC256: preferAAC256
                )
                let localFilePresent = !local.filePath.isEmpty && fm.fileExists(atPath: local.filePath)
                let audioAlreadyMatches = localFilePresent
                    && transcodeMatches
                    && (remoteSHA == nil || remoteSHA == localSHA)

                if audioAlreadyMatches {
                    // Tag/rating/loved/play-only change: update metadata in DB, NEVER re-download audio!
                    metadataOnly.append(merged)
                } else {
                    // Restore source audio format attributes so upgrading from AAC-256 back to lossless
                    // resolves the true lossless destination extension and records lossless metadata.
                    var transferTrack = merged
                    transferTrack.format = remoteTrack.format
                    transferTrack.codecName = remoteTrack.codecName
                    transferTrack.isLossless = remoteTrack.isLossless
                    transferTrack.isHiRes = remoteTrack.isHiRes
                    transferTrack.bitrateKbps = remoteTrack.bitrateKbps
                    transferTrack.sampleRate = remoteTrack.sampleRate
                    transferTrack.bitDepth = remoteTrack.bitDepth
                    transferTrack.channels = remoteTrack.channels
                    transferTrack.fileSize = remoteTrack.fileSize
                    transferTrack.durationSeconds = remoteTrack.durationSeconds
                    if isShared || peerBase > local.playCountSyncedBaseline {
                        // The file can take long to arrive, or never does. What this Mac has counted is noted before.
                        var counted = local
                        counted.playCountSyncedBaseline = merged.playCountSyncedBaseline
                        counted.playCount = merged.playCount
                        counted.skipCount = merged.skipCount
                        counted.lastPlayed = merged.lastPlayed
                        metadataOnly.append(counted)
                    }
                    needingTransfer.append(transferTrack)
                }
            } else {
                needingTransfer.append(remoteTrack)
            }
        }
        return (metadataOnly, needingTransfer, updatedPeerPlayBaselines)
    }

    private func buildUpdatedPlaylistSnapshot(for playlist: ManualPlaylist) async throws -> SyncPlaylistSnapshot {
        let previous = persistedState.playlistSnapshots[playlist.id] ?? SyncPlaylistSnapshot(
            playlistID: playlist.id,
            name: "",
            metadataUpdatedAt: .distantPast,
            originDeviceID: localPeerID,
            entries: []
        )
        // Songs deleted from this device are gone from its playlists too. They must stay in the playlist on the Mac.
        let gone = Set(previous.liveTrackIDs).subtracting(playlist.trackIDs)
        var absent = gone
        if !gone.isEmpty {
            let present = try await database.fetchTracks(ids: Array(gone))
            absent.subtract(present.map(\.id))
        }
        return previous.reconciled(with: playlist, originDeviceID: localPeerID, absentTrackIDs: absent)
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
        peerBrowser.onAccessDenied = { [weak self] denied in
            Task { @MainActor [weak self] in
                self?.handleLocalNetworkAccess(denied: denied)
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
        let leavingToken = notificationCenter.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppWillResignActive()
            }
        }
        lifecycleTokens.append(contentsOf: [bgToken, fgToken, leavingToken])
        #endif
    }

    private func registerBackgroundTaskHandlers() {
        backgroundTasks.registerSystemHandlers(
            onContinuedTask: { [weak self] handle in
                self?.handleContinuedTaskLaunched(handle)
            },
            onOvernightTopUp: { [weak self] in
                await self?.runOvernightTopUp() ?? false
            },
            onExpiration: { [weak self] in
                self?.handleBackgroundTaskExpiration()
            }
        )
    }

    /// The night task. The app can still be the one that iOS cut short in an earlier background sync, and what stopped
    /// that one must not stop this one.
    func runOvernightTopUp() async -> Bool {
        isBackgroundExpirationActive = false
        try? await reloadPairedPeers()
        let overnightPeers = pairedPeers.filter { $0.scope.allowOvernightChargingTopUp }
        guard !overnightPeers.isEmpty else { return true }

        let alreadyReachable = overnightPeers.contains { resolveSyncEndpoint(forPeerID: $0.peerID) != nil }
        var startedDiscovery = false
        if !alreadyReachable {
            startedDiscovery = true
            isOvernightDiscoveryActive = true
            peerBrowser.start()
            let deadline = Date().addingTimeInterval(6.0)
            while Date() < deadline && !Task.isCancelled && !isBackgroundExpirationActive {
                if overnightPeers.contains(where: { resolveSyncEndpoint(forPeerID: $0.peerID) != nil }) {
                    break
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer {
            if startedDiscovery {
                isOvernightDiscoveryActive = false
                if !isAppInForeground {
                    peerBrowser.stop()
                }
            }
        }

        var allSucceeded = true
        for peer in overnightPeers {
            guard !Task.isCancelled && !isBackgroundExpirationActive else {
                allSucceeded = false
                break
            }
            guard resolveSyncEndpoint(forPeerID: peer.peerID) != nil else { continue }
            await syncNow(preferredPeerIDString: peer.peerID)
            if case .idle = phase {
                continue
            } else {
                allSucceeded = false
            }
        }

        await refreshOvernightScheduleFromPairedPeers()
        return allSucceeded
    }

    private func loadPersistedPeersAndCatalog() async {
        try? await reloadPairedPeers()
        // Defer refreshScopeCatalog() until MobileSyncScopeEditorView opens so cold launch
        // never triggers a duplicate 50k-track load + AlbumGrouper pass (E-P0-2).
        await refreshOvernightScheduleFromPairedPeers()
    }

    public func reloadPairedPeers() async throws {
        let peers = try await database.fetchSyncPeers()
        pairedPeers = peers
        if let activeID = selectedScopePeerID,
           let matched = peers.first(where: { $0.peerID == activeID }) {
            scope = matched.scope
            lastSyncDate = peers.compactMap(\.lastSyncAt).max()
        } else if let first = peers.first {
            selectedScopePeerID = first.peerID
            scope = first.scope
            lastSyncDate = peers.compactMap(\.lastSyncAt).max()
        } else {
            selectedScopePeerID = nil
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

    /// Creates an authenticated TLS 1.2 PSK `SyncClientSession` for Studio Link or SKS3 sidecar sync.
    public func makeStudioLinkSession(forPeerID peerID: String) -> SyncClientSession? {
        guard let endpoint = resolveSyncEndpoint(forPeerID: peerID) else { return nil }
        return SyncClientSession(
            endpoint: endpoint,
            serverPeerID: peerID,
            clientPeerID: localPeerID,
            pskStore: pskStore
        )
    }

    // MARK: - N5 SKS3 Full-Fidelity Collector Sidecar Sync

    /// Collects all local collector sidecar entities (including tombstones and full play-event history
    /// without truncation) into an `SKS3SidecarBundle`, optionally scoped to `scope`.
    public func buildLocalSidecarBundle(
        forScope scope: SyncScopeConfiguration? = nil, playsAfter lastPlay: Int64? = nil
    ) async throws -> SKS3SidecarBundle {
        let albumNotes = await albumNotesStore?.allNotes() ?? []
        let fullBundle = try await database.fetchLocalSidecarBundle(
            originDeviceID: localPeerID,
            albumNotes: albumNotes,
            playsAfter: lastPlay
        )
        return try await filterSidecarBundle(fullBundle, forScope: scope, referenceLocalBundle: fullBundle)
    }

    /// Merges an incoming remote `SKS3SidecarBundle` deterministically via `SidecarMergeEngine`
    /// (timestamp precedence, link unioning, tombstone suppression, durable full-history play-event dedup)
    /// and applies it atomically via `LibraryDatabase.applyMergedSidecarBundle` + `LocalAlbumNotesStore`.
    @discardableResult
    public func applyRemoteSidecarBundle(
        _ remote: SKS3SidecarBundle,
        scope: SyncScopeConfiguration? = nil
    ) async throws -> Int {
        let result = try await applyRemoteSidecarBundleReturningScoped(remote, scope: scope)
        return result.appliedCount
    }

    private func applyRemoteSidecarBundleReturningScoped(
        _ remote: SKS3SidecarBundle,
        scope: SyncScopeConfiguration? = nil,
        playsAfter lastPlay: Int64? = nil
    ) async throws -> (appliedCount: Int, scopedRemote: SKS3SidecarBundle) {
        let local = try await buildLocalSidecarBundle(playsAfter: lastPlay)
        let resolvedScope = try await Self.resolveSidecarScope(for: scope, database: database)
        let (scopedRemote, merged, newPlays) = await Self.mergeSidecar(remote, into: local, scope: resolvedScope)

        try await database.applyMergedSidecarBundle(
            merged,
            allowedTrackIDs: resolvedScope.allowedTrackIDs,
            allowedAlbumKeys: resolvedScope.allowedAlbumKeys,
            includeLibraryWideRecords: resolvedScope.includeLibraryWideRecords
        )

        // Backfill `play_history` UI entries for newly added play events whose tracks exist locally.
        for start in stride(from: 0, to: newPlays.count, by: 1_000) {
            try? await database.insertPlayHistory(of: Array(newPlays[start..<min(start + 1_000, newPlays.count)]))
        }

        // Reconcile `LocalAlbumNotesStore` with merged album notes and album-note tombstones.
        var appliedNotesCount = 0
        if let notesStore = albumNotesStore {
            var albumNoteTombstones: [String: Date] = [:]
            for t in merged.tombstones where SidecarMergeEngine.canonicalEntityKind(t.entityKind) == SidecarMergeEngine.EntityKind.albumNote {
                let normKey = t.entityID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let existing = albumNoteTombstones[normKey] {
                    if t.deletedAt > existing { albumNoteTombstones[normKey] = t.deletedAt }
                } else {
                    albumNoteTombstones[normKey] = t.deletedAt
                }
            }

            let existingLocalNotes = await notesStore.allNotes()
            for localNote in existingLocalNotes {
                let normKey = localNote.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let allowedAlbumKeys = resolvedScope.allowedAlbumKeys, !allowedAlbumKeys.contains(normKey) {
                    continue
                }
                if let deletedAt = albumNoteTombstones[normKey], deletedAt >= localNote.updatedAt {
                    try await notesStore.delete(forKey: localNote.albumKey)
                    appliedNotesCount += 1
                }
            }

            let currentLocalNotes = await notesStore.allNotes()
            let localNotesByKey = Dictionary(
                currentLocalNotes.map {
                    ($0.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0)
                },
                uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
            )
            var localKeysByNormKey: [String: [String]] = [:]
            for localNote in currentLocalNotes {
                let normKey = localNote.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                localKeysByNormKey[normKey, default: []].append(localNote.albumKey)
            }
            for note in merged.albumNotes where !note.isEmpty {
                let normKey = note.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let allowedAlbumKeys = resolvedScope.allowedAlbumKeys, !allowedAlbumKeys.contains(normKey) {
                    continue
                }
                let existing = localNotesByKey[normKey]
                if existing == nil
                    || (note.updatedAt >= existing!.updatedAt
                        && (note.note != existing!.note || note.acquiredNote != existing!.acquiredNote)) {
                    if let existing, existing.albumKey != note.albumKey {
                        try await notesStore.delete(forKey: existing.albumKey)
                    }
                    for variantKey in localKeysByNormKey[normKey] ?? [] where variantKey != note.albumKey && variantKey != existing?.albumKey {
                        try await notesStore.delete(forKey: variantKey)
                    }
                    _ = try await notesStore.save(note)
                    appliedNotesCount += 1
                }
            }
        }

        let appliedCount = Self.countAppliedChanges(
            local: local,
            merged: merged,
            newPlayEventsCount: newPlays.count,
            appliedNotesCount: appliedNotesCount
        )
        return (appliedCount: appliedCount, scopedRemote: scopedRemote)
    }

    /// With a long listening history this takes a while, so it runs away from the main thread.
    nonisolated private static func mergeSidecar(
        _ remote: SKS3SidecarBundle, into local: SKS3SidecarBundle, scope: ResolvedSidecarScope
    ) async -> (scopedRemote: SKS3SidecarBundle, merged: SKS3SidecarBundle, newPlays: [PlayEventRecord]) {
        var scopedRemote = remote
        if scope.isScoped {
            scopedRemote = SidecarMergeEngine.filter(
                bundle: remote,
                allowedTrackIDs: scope.allowedTrackIDs,
                allowedAlbumKeys: scope.allowedAlbumKeys,
                includeLibraryWideRecords: scope.includeLibraryWideRecords,
                allowedEntityIDsByKind: SidecarMergeEngine.allowedEntityIDsByKind(
                    from: local, allowedTrackIDs: scope.allowedTrackIDs, allowedAlbumKeys: scope.allowedAlbumKeys
                )
            )
        }
        let merged = SidecarMergeEngine.merge(local: local, incoming: scopedRemote)
        let known = Set(local.playEvents.map(SidecarMergeEngine.playEventDeduplicationKey))
        let newPlays = merged.playEvents.filter { !known.contains(SidecarMergeEngine.playEventDeduplicationKey(for: $0)) }
        return (scopedRemote, merged, newPlays)
    }

    /// Exchanges SKS3 collector sidecar state over an already connected `SyncClientSession`,
    /// strictly scoping by `scope`, serializing concurrent sync requests, and paginating both
    /// outgoing upload and incoming download below 4 MiB per SKS2 frame.
    @discardableResult
    public func syncSidecarBundle(
        using session: SyncClientSession,
        scope: SyncScopeConfiguration? = nil
    ) async throws -> SKS3SidecarBundle {
        let previous = sidecarSyncTailTask
        let task = Task<SKS3SidecarBundle, Error> { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            return try await self.performSyncSidecarBundle(using: session, scope: scope)
        }
        sidecarSyncTailTask = Task<Void, Never> { @MainActor in
            _ = try? await task.value
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performSyncSidecarBundle(
        using session: SyncClientSession,
        scope: SyncScopeConfiguration?
    ) async throws -> SKS3SidecarBundle {
        // Most syncs find nothing new. Then only two marks are compared, and otherwise plays since the last time are enough.
        let resolved = try await Self.resolveSidecarScope(for: scope, database: database)
        let before = try await sidecarMark(of: resolved)
        let mac = await session.serverPeerID
        let marks = persistedState.peerMetadata[mac]?.sidecarMarks ?? []
        let today = Date().timeIntervalSince1970 / 86_400
        // Once a week everything is compared, in case the marks were wrong about something.
        var last = marks.count == 3 && abs(today - (Double(marks[2]) ?? 0)) < 7 ? (here: marks[0], mac: marks[1]) : nil
        if let marks = last {
            let answer = try await session.syncSidecarBundle(SKS3SidecarBundle(originDeviceID: localPeerID, knownMark: marks.mac))
            if marks.here == before, answer.mark == marks.mac { return answer }
            // An older backup is on the Mac, or plays were deleted there, or it has an older version that knows no marks.
            if answer.mark?.isEmpty != false { last = nil }
            try Task.checkCancellation()
        }
        let lastPlay = try await database.lastPlay(ofMark: last?.here, trackIDs: resolved.allowedTrackIDs)
        var scopedLocal = try await buildLocalSidecarBundle(forScope: scope, playsAfter: lastPlay)
        scopedLocal.knownMark = lastPlay == nil ? "" : last?.mac
        scopedLocal.mark = before
        try Task.checkCancellation()
        let accumulatedRemote = try await session.syncSidecarBundlePaginated(scopedLocal)
        try Task.checkCancellation()
        let result = try await applyRemoteSidecarBundleReturningScoped(
            accumulatedRemote, scope: scope,
            // The Mac may have sent its whole history. Then the one here says what of it is new.
            playsAfter: accumulatedRemote.playEvents.count < 1_000 ? lastPlay : nil
        )
        if accumulatedRemote.mark?.isEmpty == true {
            // That happened after the question. The next sync sends it everything once more.
            persistedState.peerMetadata[mac]?.sidecarMarks = nil
        } else if let mark = accumulatedRemote.mark, try await sidecarMark(of: resolved) == before {
            // Something played or written meanwhile was not in the exchange, and then the next sync makes another one.
            persistedState.peerMetadata[mac]?.sidecarMarks = [before, mark, lastPlay == nil ? "\(today)" : marks[2]]
        }
        return result.scopedRemote
    }

    private func sidecarMark(of scope: ResolvedSidecarScope) async throws -> String {
        let notes = await albumNotesStore?.allNotes() ?? []
        return try await database.sidecarMark(albumNotes: notes, trackIDs: scope.allowedTrackIDs, albumKeys: scope.allowedAlbumKeys)
    }

    /// Connects to a paired Mac on demand and executes an SKS3 collector sidecar bundle exchange.
    @discardableResult
    public func syncSidecarBundle(preferredPeerIDString: String? = nil) async throws -> SKS3SidecarBundle {
        try await reloadPairedPeers()
        guard let peer = selectTargetPeerForSync(preferredPeerID: preferredPeerIDString) else {
            throw MobileSyncClientError.noPairedMac
        }
        guard let session = makeStudioLinkSession(forPeerID: peer.peerID) else {
            throw MobileSyncClientError.pairedMacNotInRange(peer.displayName)
        }
        try await session.connect(timeoutSeconds: 10.0)
        defer { Task { await session.disconnect() } }
        return try await syncSidecarBundle(using: session, scope: peer.scope)
    }

    private struct ResolvedSidecarScope: Sendable {
        let allowedTrackIDs: Set<UUID>?
        let allowedAlbumKeys: Set<String>?
        let includeLibraryWideRecords: Bool

        var isScoped: Bool {
            allowedTrackIDs != nil || allowedAlbumKeys != nil || !includeLibraryWideRecords
        }
    }

    /// Reads and sorts every song, so it runs away from the main thread.
    nonisolated private static func resolveSidecarScope(
        for scope: SyncScopeConfiguration?, database: LibraryDatabase
    ) async throws -> ResolvedSidecarScope {
        guard let scope, !(scope.syncEntireLibrary && scope.spaceLimitBytes == nil) else {
            return ResolvedSidecarScope(
                allowedTrackIDs: nil,
                allowedAlbumKeys: nil,
                includeLibraryWideRecords: true
            )
        }

        let allTracks = try await database.fetchAllTracks().filter { !$0.isOffline }
        let allManualPlaylists = try await database.fetchManualPlaylists()
        let allSmartPlaylists = try await database.fetchSmartPlaylists()
        let virtualTags = (try? await database.fetchVirtualTags()) ?? VirtualTagDefinition.builtIns
        let sources = (try? await database.fetchSources()) ?? []
        let sourceNames = Dictionary(
            sources.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )

        let selectedManualPlaylists: [ManualPlaylist] = scope.syncEntireLibrary
            ? allManualPlaylists
            : allManualPlaylists.filter { scope.manualPlaylistIDs.contains($0.id) }
        let manualTrackIDs = Set(selectedManualPlaylists.flatMap(\.trackIDs))

        let selectedSmartPlaylists: [SmartPlaylist] = scope.syncEntireLibrary
            ? allSmartPlaylists
            : allSmartPlaylists.filter { scope.smartPlaylistIDs.contains($0.id) }
        var smartTrackIDs: Set<UUID> = []
        if !selectedSmartPlaylists.isEmpty {
            let evaluator = SmartPlaylistEvaluator()
            for sp in selectedSmartPlaylists {
                let matched = evaluator.evaluate(
                    sp,
                    tracks: allTracks,
                    virtualTagDefinitions: virtualTags,
                    sourceNames: sourceNames,
                    randomSeed: sp.syncRandomSeed,
                    manualPlaylists: allManualPlaylists,
                    smartPlaylists: allSmartPlaylists
                )
                smartTrackIDs.formUnion(matched.map(\.id))
            }
        }

        var mostPlayedIDs: Set<UUID> = []
        if let topCount = scope.includeMostPlayedCount, topCount > 0 {
            let ranked = allTracks.sorted { lhs, rhs in
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.rating != rhs.rating { return lhs.rating > rhs.rating }
                let lDate = lhs.lastPlayed ?? .distantPast
                let rDate = rhs.lastPlayed ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            mostPlayedIDs = Set(ranked.prefix(topCount).map(\.id))
        }

        var recentlyAddedIDs: Set<UUID> = []
        if let recentCount = scope.includeRecentlyAddedCount, recentCount > 0 {
            let ranked = allTracks.sorted { lhs, rhs in
                if lhs.dateAdded != rhs.dateAdded { return lhs.dateAdded > rhs.dateAdded }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            recentlyAddedIDs = Set(ranked.prefix(recentCount).map(\.id))
        }

        var matchedTracks: [Track] = []
        for track in allTracks where scope.includes(
            track: track,
            manualPlaylistTrackIDs: manualTrackIDs,
            smartPlaylistTrackIDs: smartTrackIDs,
            mostPlayedTrackIDs: mostPlayedIDs,
            recentlyAddedTrackIDs: recentlyAddedIDs
        ) {
            matchedTracks.append(track)
        }

        let finalTracks: [Track]
        if let limitBytes = scope.spaceLimitBytes, limitBytes > 0 {
            let prioritized = matchedTracks.sorted { lhs, rhs in
                if lhs.isLoved != rhs.isLoved { return lhs.isLoved }
                if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                if lhs.dateAdded != rhs.dateAdded { return lhs.dateAdded > rhs.dateAdded }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            var kept: [Track] = []
            var running: Int64 = 0
            for track in prioritized {
                let est = Self.estimateScopedTransferBytes(
                    for: track,
                    saveSpaceAAC256: scope.saveSpaceTranscodeAAC256
                )
                if running + est <= limitBytes {
                    kept.append(track)
                    running += est
                }
            }
            finalTracks = kept
        } else {
            finalTracks = matchedTracks
        }

        var allowedTrackIDs: Set<UUID> = []
        var allowedAlbumKeys: Set<String> = Set(
            scope.albumKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        for track in finalTracks {
            allowedTrackIDs.insert(track.id)
            allowedAlbumKeys.insert(AlbumGrouper.canonicalAlbumKey(for: track).lowercased())
        }

        return ResolvedSidecarScope(
            allowedTrackIDs: allowedTrackIDs,
            allowedAlbumKeys: allowedAlbumKeys,
            includeLibraryWideRecords: false
        )
    }

    nonisolated static func estimateScopedTransferBytes(for track: Track, saveSpaceAAC256: Bool) -> Int64 {
        let originalSize = max(0, track.fileSize)
        let format: AudioFormat
        if track.format != .unknown {
            format = track.format
        } else {
            let ext = URL(fileURLWithPath: track.filePath).pathExtension
            format = AudioFormat.from(fileExtension: ext)
        }
        guard saveSpaceAAC256 && format.isEligibleForAAC256SyncTranscode else {
            return originalSize
        }
        let duration = track.effectiveDurationSeconds
        if duration > 0 {
            let estimated = Int64(clamped: (duration * 32_000.0 + 96_000).rounded())
            if originalSize > 0 {
                return min(originalSize, max(16_384, estimated))
            }
            return max(16_384, estimated)
        }
        return originalSize > 0 ? max(16_384, Int64(Double(originalSize) * 0.35)) : 0
    }

    /// Filters a sidecar bundle strictly to the tracks and albums authorized by `scope`.
    private func filterSidecarBundle(
        _ bundle: SKS3SidecarBundle,
        forScope scope: SyncScopeConfiguration?,
        referenceLocalBundle: SKS3SidecarBundle? = nil
    ) async throws -> SKS3SidecarBundle {
        let resolvedScope = try await Self.resolveSidecarScope(for: scope, database: database)
        guard resolvedScope.isScoped else {
            return bundle
        }

        let allowedEntityIDsByKind = SidecarMergeEngine.allowedEntityIDsByKind(
            from: referenceLocalBundle ?? bundle,
            allowedTrackIDs: resolvedScope.allowedTrackIDs,
            allowedAlbumKeys: resolvedScope.allowedAlbumKeys
        )

        return SidecarMergeEngine.filter(
            bundle: bundle,
            allowedTrackIDs: resolvedScope.allowedTrackIDs,
            allowedAlbumKeys: resolvedScope.allowedAlbumKeys,
            includeLibraryWideRecords: resolvedScope.includeLibraryWideRecords,
            allowedEntityIDsByKind: allowedEntityIDsByKind
        )
    }

    private static func countAppliedChanges(
        local: SKS3SidecarBundle,
        merged: SKS3SidecarBundle,
        newPlayEventsCount: Int,
        appliedNotesCount: Int
    ) -> Int {
        var count = newPlayEventsCount + appliedNotesCount

        let localEditions = Dictionary(local.physicalEditions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.physicalEditions.filter { localEditions[$0.id] != $0 }.count

        let localLinks = Dictionary(local.physicalEditionLinks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.physicalEditionLinks.filter { localLinks[$0.id] != $0 }.count

        let localBookmarkIDs = Set(local.bookmarks.map(\.id))
        count += merged.bookmarks.filter { !localBookmarkIDs.contains($0.id) }.count

        let localLoops = Dictionary(local.practiceLoops.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.practiceLoops.filter { localLoops[$0.id] != $0 }.count

        let localMarginalia = Dictionary(local.marginalia.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.marginalia.filter { localMarginalia[$0.id] != $0 }.count

        let localQueues = Dictionary(local.savedQueues.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.savedQueues.filter { localQueues[$0.id] != $0 }.count

        let localDose = Dictionary(local.hearingDoseRecords.map { ($0.dayKey, $0) }, uniquingKeysWith: { _, latest in latest })
        count += merged.hearingDoseRecords.filter { localDose[$0.dayKey] != $0 }.count

        let localTombstones = Set(local.tombstones)
        count += merged.tombstones.filter { !localTombstones.contains($0) }.count

        return count
    }

    private func resolveSyncEndpoint(forPeerID peerID: String) -> NWEndpoint? {
        if let discovered = discoveredMacs.first(where: { $0.peerID == peerID }) {
            return discovered.endpoint
        }
        return cachedEndpointsByPeerID[peerID]
    }

    /// The user chose different music, and the Mac does not know yet or its songs have not been fetched yet.
    private func hasPendingScopeChange(forPeerID peerID: String) -> Bool {
        let meta = persistedState.peerMetadata[peerID]
        return meta?.hasUnpushedScopeChange == true || meta?.needsFullScopePull == true
    }

    /// Retries tracks that arrived without a file hash via a full-scope pull at most once when discovered,
    /// whenever the set of such tracks changes, or at most once every 24 hours so a permanently unreadable
    /// Mac file never causes an endless full-library pull loop or bypasses the auto-sync cooldown.
    internal nonisolated static func shouldRetryMissingHashPull(
        missingHashIDs: Set<UUID>,
        lastRetryAt: Date?,
        now: Date,
        retryInterval: TimeInterval = 86_400
    ) -> Bool {
        guard !missingHashIDs.isEmpty else { return false }
        guard let lastRetryAt else { return true }
        return now.timeIntervalSince(lastRetryAt) >= retryInterval
    }

    internal nonisolated static func updatedMissingHashRetryState(
        previousIDs: Set<UUID>,
        previousRetryAt: Date?,
        currentIDs: Set<UUID>,
        didPerformFullPull: Bool,
        now: Date
    ) -> (ids: Set<UUID>, lastRetryAt: Date?) {
        let effectiveIDs = didPerformFullPull ? currentIDs : previousIDs.union(currentIDs)
        guard !effectiveIDs.isEmpty else { return ([], nil) }
        if effectiveIDs != previousIDs {
            // The set of unreadable tracks changed: if this sync already did a full pull, record `now`
            // only if every track in `effectiveIDs` was already missing before; otherwise allow one retry.
            let hasNewTrack = !effectiveIDs.isSubset(of: previousIDs)
            return (effectiveIDs, hasNewTrack ? nil : (didPerformFullPull ? now : previousRetryAt))
        }
        return (effectiveIDs, didPerformFullPull ? now : previousRetryAt)
    }

    /// "Sync Now" was pressed on this Mac since the last sync with it.
    private func isAskedFor(by mac: SyncDiscoveredMac) -> Bool {
        guard let wish = mac.wish, mac.isWish(forPeer: localPeerID), let answered = answeredWishes[mac.peerID] else { return false }
        return wish != answered
    }

    private func scheduleAutoSyncIfEligible(for macs: [SyncDiscoveredMac]) {
        guard autoSyncEnabled, isAppInForeground else { return }
        guard !isActivelySyncing, !isStartingSync else { return }
        if case .pairing = phase { return }
        if macs.contains(where: { isAskedFor(by: $0) }) {
            stoppedByUser = false
        } else if stoppedByUser {
            return
        } else if case .storageFull = phase {
            return
        }

        guard let targetPeerID = nextMacForAutoSync(among: macs) else { return }

        autoSyncDebounceTask?.cancel()
        let delayNanos = UInt64(autoSyncDebounceSeconds * 1_000_000_000)
        autoSyncDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            guard self.autoSyncEnabled, self.isAppInForeground, !self.isActivelySyncing, !self.stoppedByUser else { return }
            guard self.resolveSyncEndpoint(forPeerID: targetPeerID) != nil else { return }
            self.lastAutoSyncStartedAtByPeer[targetPeerID] = Date()
            await self.syncNow(preferredPeerIDString: targetPeerID)
        }
    }

    private func lastTurn(of peerID: String) -> Date? {
        [lastAutoSyncCompletedAtByPeer[peerID], lastAutoSyncStartedAtByPeer[peerID]].compactMap { $0 }.max()
    }

    /// An interrupted sync goes on first. Otherwise the Mac that has waited longest is next, so that a second Mac in
    /// reach gets its turn too. A try that failed counts as a turn: a Mac that forgot this device must not keep the
    /// other one waiting for ever.
    func nextMacForAutoSync(among macs: [SyncDiscoveredMac], now: Date = Date()) -> String? {
        let ready = pairedPeers.map(\.peerID).filter { peerID in
            guard let mac = macs.first(where: { $0.peerID == peerID }) else { return false }
            if isAskedFor(by: mac) { return true }
            if let lastAuto = lastAutoSyncCompletedAtByPeer[peerID],
               now.timeIntervalSince(lastAuto) < autoSyncCooldownSeconds {
                return hasPendingScopeChange(forPeerID: peerID) || activeCheckpoint?.peerID == peerID
            }
            return true
        }
        if let asking = macs.first(where: { isAskedFor(by: $0) && ready.contains($0.peerID) }) { return asking.peerID }
        if let interrupted = activeCheckpoint?.peerID, ready.contains(interrupted),
           now.timeIntervalSince(lastAutoSyncStartedAtByPeer[interrupted] ?? .distantPast) >= autoSyncCooldownSeconds {
            return interrupted
        }
        return ready.min { first, second in
            (lastTurn(of: first) ?? .distantPast) < (lastTurn(of: second) ?? .distantPast)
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
            return String(localized: "Skipped \(countText(wmaCount, "WMA file")). \(SupportedMobileFormats.wmaRefusalReason)")
        }
        return String(localized: "Skipped \(countText(tracks.count, "unsupported file")).")
    }

    private static func formatFailedSummary(tracks: [Track]) -> String? {
        guard !tracks.isEmpty else { return nil }
        let names = tracks.prefix(3).map(\.displayTitle).joined(separator: ", ")
        let more = tracks.count > 3 ? String(localized: " and \(tracks.count - 3) more") : ""
        let songs = tracks.count == 1 ? String(localized: "1 song") : String(localized: "\(tracks.count) songs")
        return String(localized: "Your Mac could not send \(songs): \(names)\(more). SonoKeep tries again on the next sync. ")
            + String(localized: "If this keeps happening, check that the files are still on your Mac.")
    }

    private static func formatOverLimitSummary(tracks: [Track]) -> String? {
        guard !tracks.isEmpty else { return nil }
        let names = tracks.prefix(3).map(\.displayTitle).joined(separator: ", ")
        let more = tracks.count > 3 ? String(localized: " and \(tracks.count - 3) more") : ""
        let songs = tracks.count == 1 ? String(localized: "1 song was") : String(localized: "\(tracks.count) songs were")
        return String(localized: "\(songs) left out to stay within your sync space limit: \(names)\(more). Raise the limit to get the rest.")
    }

    private static func loadPersistedState(from url: URL) -> MobilePersistedSyncState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        return try? dec.decodeStored(MobilePersistedSyncState.self, from: data)
    }

    /// Returns when the state is on disk. For when iOS may end the app right after.
    private func savePersistedState() {
        stateRevision += 1
        stateWriter.write(persistedState, revision: stateRevision)
    }

    /// Writes the state as it is now without holding up the screen. Await the value where it has to be on disk first.
    @discardableResult
    private func savePersistedStateInBackground() -> Task<Void, Never> {
        stateRevision += 1
        let revision = stateRevision
        let state = persistedState
        let writer = stateWriter
        return Task.detached(priority: .userInitiated) {
            writer.write(state, revision: revision)
        }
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

extension LibraryDatabase {
    /// Saves a playlist with the changes of the Mac. Returns false, and saves nothing, when it is no longer the one they
    /// were added to: the user changed or deleted it on this device meanwhile.
    func saveMergedPlaylist(_ merged: ManualPlaylist, over seen: ManualPlaylist, from peerID: String) throws -> Bool {
        guard let current = try fetchManualPlaylist(id: seen.id), current == seen else { return false }
        try upsertManualPlaylist(merged, originDeviceID: peerID)
        return true
    }
}

private struct MobileSyncManagerEnvironmentKey: EnvironmentKey {
    static let defaultValue: MobileSyncManager? = nil
}

public extension EnvironmentValues {
    var mobileSyncManager: MobileSyncManager? {
        get { self[MobileSyncManagerEnvironmentKey.self] }
        set { self[MobileSyncManagerEnvironmentKey.self] = newValue }
    }
}
