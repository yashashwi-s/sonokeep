import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepSync

// MARK: - Supporting Models for Mac iPhone Sync UI

/// Preset space limit choices for selective iPhone/iPad Wi-Fi Sync.
public enum MacSyncSpaceLimitPreset: CaseIterable, Identifiable, Sendable, Hashable {
    case unlimited
    case gb8
    case gb16
    case gb32
    case gb64
    case gb128
    case gb256
    case gb512
    case custom(Int64)

    public static var allCases: [MacSyncSpaceLimitPreset] {
        [.unlimited, .gb8, .gb16, .gb32, .gb64, .gb128, .gb256, .gb512]
    }

    /// Returns standard presets plus `.custom(bytes)` when `bytes` does not match a standard preset,
    /// so SwiftUI pickers never lose or truncate iOS-configured custom space limits.
    public static func cases(including bytes: Int64?) -> [MacSyncSpaceLimitPreset] {
        let resolved = from(bytes: bytes)
        if case .custom = resolved {
            return allCases + [resolved]
        }
        return allCases
    }

    public var id: Int64 { rawValue }

    public var rawValue: Int64 {
        switch self {
        case .unlimited: return 0
        case .gb8: return 8_000_000_000
        case .gb16: return 16_000_000_000
        case .gb32: return 32_000_000_000
        case .gb64: return 64_000_000_000
        case .gb128: return 128_000_000_000
        case .gb256: return 256_000_000_000
        case .gb512: return 512_000_000_000
        case .custom(let value): return value
        }
    }

    public var bytes: Int64? {
        switch self {
        case .unlimited: return nil
        default: return rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .unlimited: return "Unlimited"
        case .gb8: return "8 GB"
        case .gb16: return "16 GB"
        case .gb32: return "32 GB"
        case .gb64: return "64 GB"
        case .gb128: return "128 GB"
        case .gb256: return "256 GB"
        case .gb512: return "512 GB"
        case .custom(let value):
            let gb = Double(value) / 1_000_000_000.0
            if abs(gb - gb.rounded()) < 0.05 {
                return "\(Int(gb.rounded())) GB (Custom)"
            }
            return String(format: "%.1f GB (Custom)", gb)
        }
    }

    public static func from(bytes: Int64?) -> MacSyncSpaceLimitPreset {
        guard let bytes, bytes > 0 else { return .unlimited }
        if let exact = Self.allCases.first(where: { $0.rawValue == bytes }) {
            return exact
        }
        return .custom(bytes)
    }
}

/// Activity row logged by `MacIPhoneSyncController` for the "Your iPhone" Activity section.
public struct MacIPhoneSyncActivity: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let title: String
    public let detail: String
    public let timestamp: Date
    public let isError: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        timestamp: Date = Date(),
        isError: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
        self.isError = isError
    }
}

// MARK: - MacIPhoneSyncController

/// Main-actor controller managing `MacCompanionSyncServer`, pairing sessions, paired iPhone/iPad peers,
/// scope editing, live transfer telemetry, and policy-aware two-way merges into `AppState`.
@MainActor
public final class MacIPhoneSyncController: ObservableObject {
    @Published public private(set) var isServerRunning: Bool = false
    @Published public private(set) var syncPort: UInt16?
    @Published public private(set) var pairedPeers: [SyncPeerRecord] = []
    @Published public var selectedPeerID: String?
    @Published public private(set) var activePairingSession: MacPairingSessionInfo?
    @Published public private(set) var pairingSecondsRemaining: Int = 0
    @Published public private(set) var telemetry: MacSyncTelemetry = MacSyncTelemetry()
    @Published public private(set) var scopeSummaryByPeerID: [String: SyncScopeResponseMessage] = [:]
    @Published public private(set) var isEstimatingScope: Bool = false
    @Published public private(set) var transcodeCacheBytes: Int64 = 0
    @Published public private(set) var statusError: String?
    @Published public private(set) var activityLog: [MacIPhoneSyncActivity] = []

    public let server: MacCompanionSyncServer
    public let transcodeCache: MacSyncTranscodeCache

    private weak var appState: AppState?
    private var pairingCountdownTask: Task<Void, Never>?
    private var scopeDebounceTask: Task<Void, Never>?
    private var hasBootstrapped = false

    public init(
        appState: AppState,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        advertiseBonjour: Bool = true
    ) {
        self.appState = appState
        self.advertiseBonjourDefault = advertiseBonjour

        let cacheDir = appState.appDataDirectory.appendingPathComponent("SyncTranscodeCache", isDirectory: true)
        let stateDir = appState.appDataDirectory.appendingPathComponent("SyncState", isDirectory: true)
        let cache = MacSyncTranscodeCache(cacheDirectory: cacheDir)
        self.transcodeCache = cache

        // Build server with Sendable weak boxes bridged back onto MainActor
        let weakController = WeakControllerBox()
        let weakState = WeakAppStateBox(appState)

        let builtServer = MacCompanionSyncServer(
            database: appState.database,
            pskStore: pskStore,
            transcodeCache: cache,
            stateDirectory: stateDir,
            smartPlaylistEvaluator: appState.smartPlaylistEvaluator,
            tagWritePolicyProvider: {
                await MainActor.run {
                    weakState.value?.preferences.tagWritePolicy ?? .neverModifyFiles
                }
            },
            onTagEditsMerged: { items in
                guard let state = await MainActor.run(body: { weakState.value }) else { return }
                let ok = await state.applyMobileSyncedTagEdits(items)
                if !ok {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: "Mac failed to commit mobile tag edits.",
                        retryable: true
                    )
                }
            },
            onLibraryDidMutate: { summary in
                await MainActor.run {
                    weakController.value?.handleLibraryMutation(summary)
                }
            },
            onTelemetryChanged: { snapshot in
                await MainActor.run {
                    weakController.value?.telemetry = snapshot
                }
            },
            onPeerPaired: { peer in
                await MainActor.run {
                    weakController.value?.handlePeerPaired(peer)
                }
            }
        )

        self.server = builtServer
        weakController.value = self
    }

    private let advertiseBonjourDefault: Bool

    deinit {
        pairingCountdownTask?.cancel()
        scopeDebounceTask?.cancel()
    }

    /// Currently selected paired peer record (defaults to first paired peer).
    public var selectedPeer: SyncPeerRecord? {
        if let id = selectedPeerID, let match = pairedPeers.first(where: { $0.peerID == id }) {
            return match
        }
        return pairedPeers.first
    }

    // MARK: - Automatic & Explicit Startup

    /// Checks persisted peers and starts `MacCompanionSyncServer` automatically when at least one
    /// iPhone or iPad is already paired so sync starts whenever both apps are open and in range.
    public func startAutomaticallyIfPaired() async {
        await refreshPeers()
        if !pairedPeers.isEmpty && !isServerRunning {
            await startServerIfNeeded()
        }
    }

    /// Called when the user opens the "Your iPhone" screen: loads peers, ensures the Wi-Fi Sync server
    /// is running, and refreshes scope size estimates and transcode cache metrics.
    public func activateForYourIPhoneScreen() async {
        hasBootstrapped = true
        await refreshPeers()
        await startServerIfNeeded()
        transcodeCacheBytes = await transcodeCache.cacheSizeBytes()
        if let peer = selectedPeer {
            await refreshScopeSummary(for: peer)
        }
    }

    /// Starts the local TLS-PSK Wi-Fi Sync server if not already running.
    public func startServerIfNeeded(advertiseBonjour: Bool? = nil) async {
        guard !isServerRunning else { return }
        do {
            let port = try await server.start(advertiseBonjour: advertiseBonjour ?? advertiseBonjourDefault)
            self.syncPort = port
            self.isServerRunning = true
            self.statusError = nil
        } catch {
            self.statusError = error.localizedDescription
            recordActivity(title: "Wi-Fi Sync server failed to start", detail: error.localizedDescription, isError: true)
        }
    }

    /// Stops the Wi-Fi Sync server and cancels any open pairing session.
    public func stopServer() async {
        pairingCountdownTask?.cancel()
        pairingCountdownTask = nil
        activePairingSession = nil
        pairingSecondsRemaining = 0
        await server.stop()
        isServerRunning = false
        syncPort = nil
    }

    // MARK: - 6-Digit Single-Use Pairing Session

    /// Opens a fresh single-use 6-digit pairing session (180 seconds) and starts the countdown timer.
    public func startPairingSession() async {
        statusError = nil
        if !isServerRunning {
            await startServerIfNeeded()
        }
        do {
            let info = try await server.startPairingSession(ttlSeconds: SyncPairingManager.defaultTTLSeconds)
            self.activePairingSession = info
            self.syncPort = info.syncPort
            self.isServerRunning = true
            self.pairingSecondsRemaining = max(0, Int(ceil(info.expiresAt.timeIntervalSinceNow)))
            startPairingCountdown(expiresAt: info.expiresAt)
            recordActivity(
                title: "Pairing code generated",
                detail: "Single-use code active for 3 minutes.",
                isError: false
            )
        } catch {
            statusError = error.localizedDescription
            recordActivity(title: "Could not start pairing", detail: error.localizedDescription, isError: true)
        }
    }

    /// Cancels the active 6-digit pairing window.
    public func cancelPairingSession() async {
        pairingCountdownTask?.cancel()
        pairingCountdownTask = nil
        activePairingSession = nil
        pairingSecondsRemaining = 0
        await server.cancelPairingSession()
    }

    private func startPairingCountdown(expiresAt: Date) {
        pairingCountdownTask?.cancel()
        pairingCountdownTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
                await MainActor.run {
                    self?.pairingSecondsRemaining = remaining
                }
                if remaining <= 0 {
                    await self?.cancelPairingSession()
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // MARK: - Paired Peers & Scope Management

    public func refreshPeers() async {
        do {
            let peers = try await server.listPairedPeers()
            self.pairedPeers = peers
            if selectedPeerID == nil || !peers.contains(where: { $0.peerID == selectedPeerID }) {
                selectedPeerID = peers.first?.peerID
            }
        } catch {
            statusError = error.localizedDescription
        }
    }

    public func refreshScopeSummary(for peer: SyncPeerRecord) async {
        isEstimatingScope = true
        defer { isEstimatingScope = false }
        do {
            let summary = try await server.computeScopeResponse(for: peer.scope)
            scopeSummaryByPeerID[peer.peerID] = summary
            statusError = nil
        } catch {
            statusError = error.localizedDescription
        }
    }

    /// Updates a peer's `SyncScopeConfiguration`, persists it to SQLite, and debounces size recalculation.
    public func updateScope(_ scope: SyncScopeConfiguration, forPeerID peerID: String) {
        if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
            pairedPeers[idx].scope = scope
        }
        scopeDebounceTask?.cancel()
        scopeDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.commitScopeUpdate(scope, forPeerID: peerID)
        }
    }

    public func commitScopeUpdate(_ scope: SyncScopeConfiguration, forPeerID peerID: String) async {
        isEstimatingScope = true
        defer { isEstimatingScope = false }
        do {
            let response = try await server.updatePeerScope(peerID: peerID, scope: scope)
            scopeSummaryByPeerID[peerID] = response
            if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
                pairedPeers[idx].scope = response.scope
            }
            statusError = nil
        } catch {
            statusError = error.localizedDescription
        }
    }

    /// Refreshes server readiness and Bonjour advertisement so an in-range iPhone/iPad syncs immediately.
    public func triggerSyncNow(forPeerID peerID: String) async {
        statusError = nil
        do {
            let port = try await server.start(advertiseBonjour: advertiseBonjourDefault)
            self.syncPort = port
            self.isServerRunning = true
            let name = pairedPeers.first(where: { $0.peerID == peerID })?.displayName ?? "iPhone"
            recordActivity(
                title: "Ready to sync \(name)",
                detail: "Waiting for \(name) on local Wi-Fi.",
                isError: false
            )
            if let peer = pairedPeers.first(where: { $0.peerID == peerID }) {
                await refreshScopeSummary(for: peer)
            }
        } catch {
            statusError = error.localizedDescription
            recordActivity(title: "Sync preparation failed", detail: error.localizedDescription, isError: true)
        }
    }

    /// Unpairs a device (deletes Keychain PSK + SQLite peer record and reloads TLS listener).
    public func unpairPeer(peerID: String) async {
        let peerName = pairedPeers.first(where: { $0.peerID == peerID })?.displayName ?? peerID
        do {
            try await server.unpairPeer(peerID: peerID)
            scopeSummaryByPeerID.removeValue(forKey: peerID)
            await refreshPeers()
            recordActivity(
                title: "Unpaired \(peerName)",
                detail: "Removed pairing key from Keychain.",
                isError: false
            )
            appState?.showToast("Device Unpaired", detail: peerName)
        } catch {
            statusError = error.localizedDescription
            recordActivity(title: "Unpair failed", detail: error.localizedDescription, isError: true)
        }
    }

    /// Clears cached AAC 256 transcodes without touching any original audio files.
    public func clearTranscodeCache() async {
        do {
            try await transcodeCache.clearCache()
            transcodeCacheBytes = 0
            recordActivity(
                title: "Cleared AAC 256 cache",
                detail: "Original audio files remain untouched.",
                isError: false
            )
        } catch {
            statusError = error.localizedDescription
        }
    }

    // MARK: - Server Callbacks

    private func handlePeerPaired(_ peer: SyncPeerRecord) {
        pairingCountdownTask?.cancel()
        pairingCountdownTask = nil
        activePairingSession = nil
        pairingSecondsRemaining = 0

        if let idx = pairedPeers.firstIndex(where: { $0.peerID == peer.peerID }) {
            pairedPeers[idx] = peer
        } else {
            pairedPeers.insert(peer, at: 0)
        }
        selectedPeerID = peer.peerID
        recordActivity(
            title: "Paired \(peer.displayName)",
            detail: "256-bit key saved in Keychain. Single-use code invalidated.",
            isError: false
        )
        appState?.showToast("Paired \(peer.displayName)", detail: "Wi-Fi Sync is ready.")

        Task {
            await refreshScopeSummary(for: peer)
        }
    }

    private func handleLibraryMutation(_ summary: MacSyncMutationSummary) {
        var parts: [String] = []
        if summary.playsAdded > 0 {
            parts.append("+\(summary.playsAdded) \(summary.playsAdded == 1 ? "play" : "plays")")
        }
        if summary.ratingsUpdated > 0 {
            parts.append("\(summary.ratingsUpdated) \(summary.ratingsUpdated == 1 ? "rating" : "ratings")")
        }
        if summary.lovedUpdated > 0 {
            parts.append("\(summary.lovedUpdated) loved")
        }
        if summary.playlistsMerged > 0 {
            parts.append("\(summary.playlistsMerged) \(summary.playlistsMerged == 1 ? "playlist" : "playlists")")
        }
        if summary.tagEditsApplied > 0 {
            let modeLabel = summary.wroteAudioFilesToDisk ? "tags written to files" : "tags in library only"
            parts.append("\(summary.tagEditsApplied) \(modeLabel)")
        }

        let peerName = pairedPeers.first(where: { $0.peerID == summary.peerID })?.displayName ?? "iPhone"
        if !parts.isEmpty {
            recordActivity(
                title: "Synced changes from \(peerName)",
                detail: parts.joined(separator: " · "),
                isError: false
            )
        }

        Task { [weak self] in
            guard let self, let state = self.appState else { return }
            if let manuals = try? await state.database.fetchManualPlaylists() {
                state.manualPlaylists = manuals
            }
            if let smarts = try? await state.database.fetchSmartPlaylists() {
                state.smartPlaylists = smarts
            }
            await state.reloadTracksFromDatabase()
            await self.refreshPeers()
            self.transcodeCacheBytes = await self.transcodeCache.cacheSizeBytes()
        }
    }

    private func recordActivity(title: String, detail: String, isError: Bool) {
        activityLog.insert(
            MacIPhoneSyncActivity(title: title, detail: detail, timestamp: Date(), isError: isError),
            at: 0
        )
        if activityLog.count > 50 {
            activityLog.removeLast(activityLog.count - 50)
        }
    }
}

// MARK: - Weak AppState Box & Controller Registry

private final class WeakAppStateBox: @unchecked Sendable {
    weak var value: AppState?
    init(_ value: AppState) { self.value = value }
}

private final class WeakControllerBox: @unchecked Sendable {
    weak var value: MacIPhoneSyncController?
}

@MainActor
private enum MacIPhoneSyncControllerRegistry {
    private final class WeakBox {
        weak var controller: MacIPhoneSyncController?
        weak var database: LibraryDatabase?
        init(controller: MacIPhoneSyncController, database: LibraryDatabase) {
            self.controller = controller
            self.database = database
        }
    }

    private static var entries: [ObjectIdentifier: WeakBox] = [:]
    private static var strongRetention: [ObjectIdentifier: MacIPhoneSyncController] = [:]

    static func controller(for appState: AppState) -> MacIPhoneSyncController {
        let key = ObjectIdentifier(appState.database)
        pruneDeadDatabases()
        if let existing = entries[key]?.controller {
            return existing
        }
        let created = MacIPhoneSyncController(appState: appState)
        entries[key] = WeakBox(controller: created, database: appState.database)
        strongRetention[key] = created
        Task { @MainActor in
            await created.startAutomaticallyIfPaired()
        }
        return created
    }

    static func teardown(for database: LibraryDatabase) {
        let key = ObjectIdentifier(database)
        let existing = strongRetention.removeValue(forKey: key)
        entries.removeValue(forKey: key)
        if let existing {
            Task { @MainActor in
                await existing.stopServer()
            }
        }
    }

    private static func pruneDeadDatabases() {
        let deadKeys = entries.compactMap { $0.value.database == nil ? $0.key : nil }
        for key in deadKeys {
            entries.removeValue(forKey: key)
            if let ctrl = strongRetention.removeValue(forKey: key) {
                Task { @MainActor in
                    await ctrl.stopServer()
                }
            }
        }
    }
}

// MARK: - AppState Extension

public extension AppState {
    /// Shared Mac iPhone/iPad Wi-Fi Sync controller bound to this `AppState`'s `LibraryDatabase`.
    var iPhoneSyncController: MacIPhoneSyncController {
        MacIPhoneSyncControllerRegistry.controller(for: self)
    }

    /// Starts the Mac Wi-Fi Sync server automatically if any iPhone or iPad is already paired.
    func startIPhoneSyncServerIfPaired() async {
        await iPhoneSyncController.startAutomaticallyIfPaired()
    }

    /// Applies merged tag edits arriving from an iPhone or iPad strictly under Mac's active
    /// `preferences.tagWritePolicy` (Read-Only Library vs Safe Tag Writing).
    ///
    /// - Under `.neverModifyFiles` (Read-Only): updates SQLite + `userEditedFields` only and NEVER modifies audio files.
    /// - Under `.canWriteTags` (Safe Tag Writing): delegates to `commitTagEdits(...)` with undo snapshots and refreshes
    ///   `contentSHA256` in SQLite for files modified on disk.
    @discardableResult
    func applyMobileSyncedTagEdits(_ items: [MacSyncedTagEditItem]) async -> Bool {
        let tracksToCommit = items
            .filter { $0.outcome.didChange }
            .map(\.outcome.mergedTrack)
        guard !tracksToCommit.isEmpty else { return true }

        let activePolicy = preferences.tagWritePolicy
        let ok = await commitTagEdits(
            updatedTracks: tracksToCommit,
            operationName: "iPhone Sync Tag Edit"
        )
        guard ok else { return false }

        // If Safe Tag Writing rewrote audio files on disk, backfill the updated file SHA-256 into SQLite.
        if activePolicy == .canWriteTags {
            for track in tracksToCommit where track.cueSheetPath == nil && track.cueTrackNumber == nil {
                let url = URL(fileURLWithPath: track.filePath)
                if let updatedHash = try? SyncSHA256.hashFile(at: url) {
                    try? await database.updateTrackContentSHA256(trackID: track.id, sha256: updatedHash)
                }
            }
        }
        return true
    }

    /// Ensures a live `"Your iPhone"` device entry exists in `pairedDevices` so it appears in the Devices sidebar.
    @discardableResult
    func ensureYourIPhoneDeviceEntry() -> PairedDeviceDescriptor {
        if let existing = pairedDevices.first(where: { $0.kind == .iphoneCompanion }) {
            return existing
        }
        let descriptor = PairedDeviceDescriptor(
            name: "Your iPhone",
            kind: .iphoneCompanion,
            mountURL: nil,
            isConnected: true
        )
        var updated = pairedDevices
        updated.insert(descriptor, at: 0)
        updatePairedDevices(updated)
        return descriptor
    }
}
