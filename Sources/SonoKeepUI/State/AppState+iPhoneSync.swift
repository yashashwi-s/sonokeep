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
        case .unlimited: return String(localized: "Unlimited")
        case .gb8: return String(localized: "8 GB")
        case .gb16: return String(localized: "16 GB")
        case .gb32: return String(localized: "32 GB")
        case .gb64: return String(localized: "64 GB")
        case .gb128: return String(localized: "128 GB")
        case .gb256: return String(localized: "256 GB")
        case .gb512: return String(localized: "512 GB")
        case .custom(let value):
            let gb = Double(value) / 1_000_000_000.0
            if abs(gb - gb.rounded()) < 0.05 {
                return String(localized: "\(Int(gb.rounded())) GB (Custom)")
            }
            return String(localized: "\(shownNumber("%.1f", gb)) GB (Custom)")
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
    /// Devices heard from in the last two minutes. The server never forgets one that left.
    @Published public private(set) var peersInRange: Set<String> = []
    @Published public private(set) var scopeSummaryByPeerID: [String: SyncScopeResponseMessage] = [:]
    @Published public private(set) var isEstimatingScope: Bool = false
    @Published public private(set) var transcodeCacheBytes: Int64 = 0
    @Published public private(set) var statusError: String?
    @Published public private(set) var activityLog: [MacIPhoneSyncActivity] = []

    public let server: MacCompanionSyncServer
    public let transcodeCache: MacSyncTranscodeCache

    private weak var appState: AppState?
    private let boundDatabase: LibraryDatabase
    private let boundLibraryGeneration: UInt64
    private var isTornDown: Bool = false
    private var isPermanentlyRetired: Bool = false
    private var pairingCountdownTask: Task<Void, Never>?
    private var scopeDebounceTask: Task<Void, Never>?
    private var mutationRefreshTask: Task<Void, Never>?
    private var afterSyncTask: Task<Void, Never>?
    /// Choices that are not in the database yet. Answers for older ones must not replace them.
    private var unsavedScopes: [String: SyncScopeConfiguration] = [:]
    /// The part of `statusError` that a successful estimate takes back.
    private var scopeError: String?
    private var hasBootstrapped = false
    private var restartTask: Task<Void, Never>?
    private var startInProgress: Task<Void, Never>?
    private var lastRestart: Date?
    private var advertisesBonjour: Bool?

    private var isActiveForBoundLibrary: Bool {
        guard !isPermanentlyRetired, let state = appState else { return false }
        let root = state.primaryState ?? state
        return root.activeLibraryGeneration == boundLibraryGeneration && !root.isSwitchingLibrary
    }

    public init(
        appState: AppState,
        pskStore: any SyncPSKStore = SyncKeychainStore(),
        advertiseBonjour: Bool = true,
        retiredInert: Bool = false
    ) {
        let root = appState.primaryState ?? appState
        self.appState = root
        self.boundDatabase = root.database
        self.boundLibraryGeneration = root.activeLibraryGeneration
        self.isPermanentlyRetired = retiredInert
        self.isTornDown = retiredInert
        self.advertiseBonjourDefault = advertiseBonjour

        let cacheDir = root.appDataDirectory.appendingPathComponent("SyncTranscodeCache", isDirectory: true)
        let identity = root.phoneSyncIdentity
        let cache = MacSyncTranscodeCache(cacheDirectory: cacheDir)
        self.transcodeCache = cache

        // Build server with Sendable weak boxes bridged back onto MainActor, bound strictly to the originating library generation & DB identity (C1 / H6)
        let weakController = WeakControllerBox()
        let weakState = WeakAppStateBox(root)
        let boundLibraryGeneration = root.activeLibraryGeneration
        let boundWaveNGeneration = root.waveNLibraryGeneration
        let boundDBID = ObjectIdentifier(root.database)

        let builtServer = MacCompanionSyncServer(
            database: root.database,
            pskStore: pskStore,
            transcodeCache: cache,
            stateDirectory: identity.stateDirectory,
            serverDisplayName: identity.displayName,
            smartPlaylistEvaluator: root.smartPlaylistEvaluator,
            tagWritePolicyProvider: {
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return .neverModifyFiles
                    }
                    return state.preferences.tagWritePolicy
                }
            },
            onTagEditsMerged: { items in
                guard let state = await MainActor.run(body: { () -> AppState? in
                    guard let s = weakState.value,
                          s.activeLibraryGeneration == boundLibraryGeneration,
                          !s.isSwitchingLibrary else {
                        return nil
                    }
                    return s
                }) else {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: String(localized: "Mac switched libraries; retry sync against the active library."),
                        retryable: true
                    )
                }
                let ok = await state.applyMobileSyncedTagEdits(items)
                if !ok {
                    // Only a library switch is worth retrying. Otherwise the files can't be written, and the
                    // server keeps the edits in the library.
                    let switchedLibrary = await MainActor.run {
                        state.activeLibraryGeneration != boundLibraryGeneration || state.isSwitchingLibrary
                    }
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: switchedLibrary
                            ? String(localized: "Mac switched libraries; retry sync against the active library.")
                            : String(localized: "SonoKeep could not write to the audio files."),
                        retryable: switchedLibrary
                    )
                }
            },
            onLibraryDidMutate: { summary in
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return
                    }
                    weakController.value?.handleLibraryMutation(summary)
                }
            },
            onTelemetryChanged: { snapshot in
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return
                    }
                    weakController.value?.telemetryDidChange(to: snapshot)
                    state.setCompanionSyncActive(snapshot.isSyncing)
                }
            },
            onPeerPaired: { peer in
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return
                    }
                    weakController.value?.handlePeerPaired(peer)
                }
            },
            studioCustomisationProvider: {
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return nil
                    }
                    let profiles = state.preferences.syncedStudioProfiles
                    let tombstones = state.preferences.deletedSyncedStudioProfileTombstones
                    let resolvedUpdatedAt = state.preferences.studioAppearanceUpdatedAt
                        ?? profiles.map(\.updatedAt).max()
                        ?? tombstones.values.max()
                    guard let updatedAt = resolvedUpdatedAt else {
                        return nil
                    }
                    return SyncedStudioCustomisation(
                        appearance: state.preferences.effectiveStudioAppearance,
                        updatedAt: updatedAt,
                        originDeviceID: "mac",
                        activeProfileID: state.preferences.activeSyncedStudioProfileID,
                        profiles: profiles.isEmpty ? nil : profiles,
                        deletedProfileTombstones: tombstones.isEmpty ? nil : tombstones,
                        artworkFrame: state.preferences.syncedStudioArtworkFrame,
                        widgetSkin: state.preferences.syncedStudioWidgetSkin
                    )
                }
            },
            onStudioCustomisationReceived: { incoming in
                await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          !state.isSwitchingLibrary else {
                        return false
                    }
                    return state.applyRemoteStudioCustomisation(incoming)
                }
            },
            onStudioLinkControl: { command, _ in
                guard let state = await MainActor.run(body: { () -> AppState? in
                    guard let s = weakState.value,
                          s.activeLibraryGeneration == boundLibraryGeneration,
                          s.waveNLibraryGeneration == boundWaveNGeneration,
                          ObjectIdentifier(s.database) == boundDBID,
                          !s.isSwitchingLibrary else {
                        return nil
                    }
                    return s
                }) else {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: String(localized: "Mac switched libraries; retry Studio Link control against the active library."),
                        retryable: true
                    )
                }
                return await state.applyStudioLinkControlCommand(command)
            },
            studioLinkMetersProvider: { _ in
                try await MainActor.run {
                    guard let state = weakState.value,
                          state.activeLibraryGeneration == boundLibraryGeneration,
                          state.waveNLibraryGeneration == boundWaveNGeneration,
                          ObjectIdentifier(state.database) == boundDBID,
                          !state.isSwitchingLibrary else {
                        throw SyncErrorMessage(
                            code: .internalError,
                            message: String(localized: "Mac switched libraries; reconnect Studio Link meters to the active library."),
                            retryable: true
                        )
                    }
                    state.noteStudioLinkMeterActivity()
                    return state.makeStudioLinkMeterPayload()
                }
            },
            onStudioLinkHandoff: { payload, _ in
                guard let state = await MainActor.run(body: { () -> AppState? in
                    guard let s = weakState.value,
                          s.activeLibraryGeneration == boundLibraryGeneration,
                          s.waveNLibraryGeneration == boundWaveNGeneration,
                          ObjectIdentifier(s.database) == boundDBID,
                          !s.isSwitchingLibrary else {
                        return nil
                    }
                    return s
                }) else {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: String(localized: "Mac switched libraries; retry handoff against the active library."),
                        retryable: true
                    )
                }
                return await state.applyStudioLinkHandoff(payload)
            },
            onSidecarSync: { bundle, _, allowedTrackIDs, allowedAlbumKeys, includeLibraryWideRecords in
                guard let state = await MainActor.run(body: { () -> AppState? in
                    guard let s = weakState.value,
                          s.activeLibraryGeneration == boundLibraryGeneration,
                          s.waveNLibraryGeneration == boundWaveNGeneration,
                          ObjectIdentifier(s.database) == boundDBID,
                          !s.isSwitchingLibrary else {
                        return nil
                    }
                    return s
                }) else {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: String(localized: "Mac switched libraries; retry sidecar sync against the active library."),
                        retryable: true
                    )
                }
                do {
                    return try await state.mergeAndExportSKS3SidecarBundle(
                        bundle,
                        originDeviceID: "mac",
                        allowedTrackIDs: allowedTrackIDs,
                        allowedAlbumKeys: allowedAlbumKeys,
                        includeLibraryWideRecords: includeLibraryWideRecords
                    )
                } catch is CancellationError {
                    throw SyncErrorMessage(
                        code: .internalError,
                        message: String(localized: "Mac switched libraries during sidecar sync; retry against the active library."),
                        retryable: true
                    )
                }
            },
            albumNotesProvider: {
                let store = await MainActor.run { weakState.value?.albumNotesStore }
                return await store?.allNotes() ?? []
            },
            onUnexpectedStop: { error in
                await MainActor.run {
                    if let controller = weakController.value { controller.serverDidStop(error) }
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
        mutationRefreshTask?.cancel()
        afterSyncTask?.cancel()
        restartTask?.cancel()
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
        guard isActiveForBoundLibrary else { return }
        await refreshPeers()
        guard isActiveForBoundLibrary else { return }
        if !pairedPeers.isEmpty && !isServerRunning {
            await startServerIfNeeded()
        }
    }

    /// Called when the user opens the "Your iPhone" screen: loads peers, starts the Wi-Fi Sync server if a device
    /// is already paired, and refreshes scope size estimates and transcode cache metrics. With nothing paired, the
    /// server waits for the user to start pairing, so opening the screen alone puts nothing on the network.
    public func activateForYourIPhoneScreen() async {
        guard isActiveForBoundLibrary else { return }
        hasBootstrapped = true
        // What went wrong before is in the activity list. While sync is off, the reason stays.
        if isServerRunning { statusError = nil }
        await refreshPeers()
        guard isActiveForBoundLibrary else { return }
        if !pairedPeers.isEmpty {
            await startServerIfNeeded()
        }
        guard isActiveForBoundLibrary else { return }
        transcodeCacheBytes = await transcodeCache.cacheSizeBytes()
        guard isActiveForBoundLibrary else { return }
        if let peer = selectedPeer {
            await refreshScopeSummary(for: peer)
        }
    }

    /// Starts the local TLS-PSK Wi-Fi Sync server if not already running.
    public func startServerIfNeeded(advertiseBonjour: Bool? = nil) async {
        // At launch and when the page is opened it is asked for twice. The later of two starts at once said "running" of a
        // service that had stopped since.
        while let startInProgress { await startInProgress.value }
        guard !isServerRunning, isActiveForBoundLibrary else { return }
        let start = Task {
            await startServer(advertiseBonjour: advertiseBonjour)
            // Here and not below: whoever waits above may go on first, and would find a start that has ended for ever.
            startInProgress = nil
        }
        startInProgress = start
        await start.value
    }

    private func startServer(advertiseBonjour: Bool?) async {
        isTornDown = false
        let advertises = advertiseBonjour ?? advertiseBonjourDefault
        advertisesBonjour = advertises
        do {
            let port = try await server.start(advertiseBonjour: advertises)
            guard isActiveForBoundLibrary, !isTornDown else {
                await server.stop()
                self.isServerRunning = false
                self.syncPort = nil
                return
            }
            self.syncPort = port
            self.isServerRunning = true
            self.statusError = nil
            if !unsavedScopes.isEmpty { saveScopesSoon() }
        } catch {
            self.statusError = error.plainText
            recordActivity(title: String(localized: "Wi-Fi Sync server failed to start"), detail: error.plainText, isError: true)
        }
    }

    /// macOS ended the running server, for example because the network went away. It is started again once by itself,
    /// after a second, so that the network can settle. If it stops again within a minute, it stays off and says so.
    private func serverDidStop(_ error: Error) {
        guard isServerRunning, !isTornDown, isActiveForBoundLibrary else { return }
        isServerRunning = false
        syncPort = nil
        let startsAgain = lastRestart.map { Date().timeIntervalSince($0) > 60 } ?? true
        if startsAgain { lastRestart = Date() }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            if startsAgain {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, !self.isTornDown, !self.isServerRunning else { return }
                await self.startServerIfNeeded(advertiseBonjour: self.advertisesBonjour)
            }
            guard !Task.isCancelled, let self, !self.isTornDown, !self.isServerRunning, self.isActiveForBoundLibrary else { return }
            await self.sayServerStaysOff(error)
        }
    }

    private func sayServerStaysOff(_ error: Error) async {
        // Its code would lead nowhere.
        if activePairingSession != nil { await cancelPairingSession() }
        guard !isServerRunning, !isTornDown else { return }
        let text = String(localized: "macOS stopped Wi-Fi Sync, and it stays off for now. It starts again when you choose Sync Now or pair a device.")
        statusError = text
        recordActivity(title: String(localized: "Wi-Fi Sync Stopped"), detail: error.plainText, isError: true)
        appState?.showToast(String(localized: "Wi-Fi Sync Stopped"), detail: text, isError: true)
    }

    /// Permanently retires this controller during a library switch so it can never be restarted against an outgoing DB (H6b).
    public func retireForLibrarySwitch() async {
        isPermanentlyRetired = true
        await stopServer()
    }

    /// Stops the Wi-Fi Sync server and cancels any open pairing session.
    public func stopServer() async {
        isTornDown = true
        restartTask?.cancel()
        restartTask = nil
        pairingCountdownTask?.cancel()
        pairingCountdownTask = nil
        scopeDebounceTask?.cancel()
        scopeDebounceTask = nil
        mutationRefreshTask?.cancel()
        mutationRefreshTask = nil
        afterSyncTask?.cancel()
        afterSyncTask = nil
        activePairingSession = nil
        pairingSecondsRemaining = 0
        appState?.releaseStudioLinkTelemetrySubscription()
        await server.stop()
        isServerRunning = false
        syncPort = nil
    }

    // MARK: - 6-Digit Single-Use Pairing Session

    /// Opens a fresh single-use 6-digit pairing session (180 seconds) and starts the countdown timer.
    public func startPairingSession() async {
        guard isActiveForBoundLibrary else { return }
        statusError = nil
        if !isServerRunning {
            await startServerIfNeeded()
        }
        guard isActiveForBoundLibrary else { return }
        do {
            let info = try await server.startPairingSession(ttlSeconds: SyncPairingManager.defaultTTLSeconds)
            guard isActiveForBoundLibrary, !isTornDown else {
                await server.cancelPairingSession()
                await server.stop()
                self.isServerRunning = false
                self.syncPort = nil
                return
            }
            self.activePairingSession = info
            self.syncPort = info.syncPort
            self.isServerRunning = true
            self.pairingSecondsRemaining = max(0, Int(ceil(info.expiresAt.timeIntervalSinceNow)))
            startPairingCountdown(expiresAt: info.expiresAt)
            recordActivity(
                title: String(localized: "Pairing code generated"),
                detail: String(localized: "Single-use code active for 3 minutes."),
                isError: false
            )
        } catch {
            statusError = error.plainText
            recordActivity(title: String(localized: "Could not start pairing"), detail: error.plainText, isError: true)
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
                if await self?.server.isPairingWindowOpen() == false {
                    await self?.pairingWindowDidClose()
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// The server closed the window before the code expired: either a device paired, or the code was guessed wrong too often.
    private func pairingWindowDidClose() async {
        // A successful pairing clears `activePairingSession` through `handlePeerPaired`; give that callback time to arrive.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        guard !Task.isCancelled, activePairingSession != nil else { return }
        await cancelPairingSession()
        statusError = String(localized: "Pairing stopped after too many wrong codes. Start again to get a new code.")
        recordActivity(title: String(localized: "Pairing stopped"), detail: String(localized: "Too many wrong codes were entered."), isError: true)
    }

    // MARK: - Paired Peers & Scope Management

    public func refreshPeers() async {
        guard isActiveForBoundLibrary else { return }
        do {
            let peers = try await server.listPairedPeers()
            guard isActiveForBoundLibrary else { return }
            self.pairedPeers = peers.map { peer in
                var peer = peer
                if let chosen = unsavedScopes[peer.peerID] { peer.scope = chosen }
                return peer
            }
            if selectedPeerID == nil || !peers.contains(where: { $0.peerID == selectedPeerID }) {
                selectedPeerID = peers.first?.peerID
            }
        } catch {
            statusError = error.plainText
        }
    }

    public func refreshScopeSummary(for peer: SyncPeerRecord) async {
        guard isActiveForBoundLibrary else { return }
        isEstimatingScope = true
        defer { isEstimatingScope = false }
        do {
            let summary = try await server.computeScopeResponse(for: peer.scope)
            guard isActiveForBoundLibrary else { return }
            // The choice was changed meanwhile.
            if let now = pairedPeers.first(where: { $0.peerID == peer.peerID }), now.scope != peer.scope { return }
            scopeSummaryByPeerID[peer.peerID] = summary
            clearScopeError()
        } catch {
            showScopeError(error)
        }
    }

    /// Only its own message. "Wi-Fi Sync did not start" was wiped away by the estimate that follows it.
    private func clearScopeError() {
        if let scopeError, statusError == scopeError { statusError = nil }
        scopeError = nil
    }

    private func showScopeError(_ error: Error) {
        scopeError = error.plainText
        statusError = scopeError
    }

    /// Updates a peer's `SyncScopeConfiguration`, persists it to SQLite, and debounces size recalculation.
    public func updateScope(_ scope: SyncScopeConfiguration, forPeerID peerID: String) {
        guard isActiveForBoundLibrary else { return }
        if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
            pairedPeers[idx].scope = scope
        }
        unsavedScopes[peerID] = scope
        saveScopesSoon()
    }

    /// All of them, because a change for one device cancels the wait of another.
    private func saveScopesSoon() {
        scopeDebounceTask?.cancel()
        scopeDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            for (peerID, scope) in self.unsavedScopes {
                guard !Task.isCancelled, self.isActiveForBoundLibrary else { return }
                // Unpaired while the one before was saved: saving would bring the device back into the list.
                guard self.unsavedScopes[peerID] == scope else { continue }
                await self.commitScopeUpdate(scope, forPeerID: peerID)
            }
        }
    }

    public func commitScopeUpdate(_ scope: SyncScopeConfiguration, forPeerID peerID: String) async {
        guard isActiveForBoundLibrary else { return }
        isEstimatingScope = true
        defer { isEstimatingScope = false }
        do {
            let response = try await server.updatePeerScope(peerID: peerID, scope: scope)
            guard isActiveForBoundLibrary else { return }
            // Something else was ticked during the save. It is saved next, and must not disappear until then.
            if let newer = unsavedScopes[peerID], newer != scope { return }
            unsavedScopes[peerID] = nil
            scopeSummaryByPeerID[peerID] = response
            if let idx = pairedPeers.firstIndex(where: { $0.peerID == peerID }) {
                pairedPeers[idx].scope = response.scope
            }
            clearScopeError()
        } catch is CancellationError {
            return
        } catch {
            if unsavedScopes[peerID] == scope { unsavedScopes[peerID] = nil }
            showScopeError(error)
        }
    }

    /// Refreshes server readiness and Bonjour advertisement so an in-range iPhone/iPad syncs immediately.
    public func triggerSyncNow(forPeerID peerID: String) async {
        guard isActiveForBoundLibrary else { return }
        statusError = nil
        do {
            let port = try await server.start(advertiseBonjour: advertiseBonjourDefault, asksForSync: true)
            guard isActiveForBoundLibrary, !isTornDown else {
                await server.stop()
                self.isServerRunning = false
                self.syncPort = nil
                return
            }
            self.syncPort = port
            self.isServerRunning = true
            let name = pairedPeers.first(where: { $0.peerID == peerID })?.displayName ?? "iPhone"
            recordActivity(
                title: String(localized: "Ready to sync \(name)"),
                detail: String(localized: "Waiting for \(name) on local Wi-Fi."),
                isError: false
            )
            if let peer = pairedPeers.first(where: { $0.peerID == peerID }) {
                await refreshScopeSummary(for: peer)
            }
        } catch {
            statusError = error.plainText
            recordActivity(title: String(localized: "Sync preparation failed"), detail: error.plainText, isError: true)
        }
    }

    public func cancelSync(ofPeerID peerID: String) async {
        await server.cancelSync(ofPeer: peerID)
    }

    /// Unpairs a device (deletes Keychain PSK + SQLite peer record and reloads TLS listener).
    public func unpairPeer(peerID: String) async {
        guard isActiveForBoundLibrary else { return }
        let peerName = pairedPeers.first(where: { $0.peerID == peerID })?.displayName ?? peerID
        do {
            try await server.unpairPeer(peerID: peerID)
            guard isActiveForBoundLibrary else { return }
            scopeSummaryByPeerID.removeValue(forKey: peerID)
            unsavedScopes[peerID] = nil
            await refreshPeers()
            recordActivity(
                title: String(localized: "Unpaired \(peerName)"),
                detail: String(localized: "Removed pairing key from Keychain."),
                isError: false
            )
            appState?.showToast(String(localized: "Device Unpaired"), detail: peerName)
        } catch {
            statusError = error.plainText
            recordActivity(title: String(localized: "Unpair failed"), detail: error.plainText, isError: true)
        }
    }

    /// Clears cached AAC 256 transcodes without touching any original audio files.
    public func clearTranscodeCache() async {
        do {
            try await transcodeCache.clearCache()
            transcodeCacheBytes = 0
            recordActivity(
                title: String(localized: "Cleared AAC 256 cache"),
                detail: String(localized: "Original audio files remain untouched."),
                isError: false
            )
        } catch {
            statusError = error.plainText
        }
    }

    // MARK: - Server Callbacks

    private func telemetryDidChange(to snapshot: MacSyncTelemetry) {
        let wasSyncing = telemetry.isSyncing
        telemetry = snapshot
        if snapshot.isSyncing {
            afterSyncTask?.cancel()
            if let peerID = snapshot.activePeerID, !peersInRange.contains(peerID) { peersInRange.insert(peerID) }
        } else if wasSyncing {
            afterSyncTask?.cancel()
            afterSyncTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.syncDidEnd()
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard !Task.isCancelled else { return }
                self?.peersInRange = []
            }
        }
        if snapshot.connectedPeerIDs.isEmpty, !peersInRange.isEmpty { peersInRange = [] }
    }

    /// "Last sync" and a choice made on the phone are only in the database.
    private func syncDidEnd() async {
        let before = selectedPeer
        await refreshPeers()
        guard isActiveForBoundLibrary, let peer = selectedPeer, peer.peerID == before?.peerID, peer.scope != before?.scope else { return }
        await refreshScopeSummary(for: peer)
    }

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
            title: String(localized: "Paired \(peer.displayName)"),
            detail: String(localized: "256-bit key saved in Keychain. Single-use code invalidated."),
            isError: false
        )
        appState?.showToast(String(localized: "Paired \(peer.displayName)"), detail: String(localized: "Wi-Fi Sync is ready."))

        Task {
            await refreshScopeSummary(for: peer)
        }
    }

    private func handleLibraryMutation(_ summary: MacSyncMutationSummary) {
        var parts: [String] = []
        if summary.playsAdded > 0 {
            parts.append("+\(countText(summary.playsAdded, "play"))")
        }
        if summary.ratingsUpdated > 0 {
            parts.append(countText(summary.ratingsUpdated, "rating"))
        }
        if summary.lovedUpdated > 0 {
            parts.append(String(localized: "\(summary.lovedUpdated) loved"))
        }
        if summary.playlistsMerged > 0 {
            parts.append(countText(summary.playlistsMerged, "playlist"))
        }
        if summary.tagEditsApplied > 0 {
            parts.append(summary.wroteAudioFilesToDisk
                ? String(localized: "\(summary.tagEditsApplied) tags written to files")
                : String(localized: "\(summary.tagEditsApplied) tags in library only"))
        }

        let peerName = pairedPeers.first(where: { $0.peerID == summary.peerID })?.displayName ?? "iPhone"
        if !parts.isEmpty {
            recordActivity(
                title: String(localized: "Synced changes from \(peerName)"),
                detail: parts.joined(separator: " · "),
                isError: false
            )
        }
        if let tagWriteError = summary.tagWriteError {
            recordActivity(
                title: String(localized: "Tags not written to files"),
                detail: String(localized: "The edits from \(peerName) are saved in your library only. \(tagWriteError)"),
                isError: true
            )
        }

        let expectedGen = self.boundLibraryGeneration
        guard !isTornDown else { return }
        mutationRefreshTask?.cancel()
        mutationRefreshTask = Task { [weak self] in
            guard let self,
                  !self.isTornDown,
                  !Task.isCancelled,
                  let state = self.appState,
                  state.activeLibraryGeneration == expectedGen,
                  !state.isSwitchingLibrary else { return }
            let targetDB = self.boundDatabase
            if let manuals = try? await targetDB.fetchManualPlaylists(),
               !self.isTornDown,
               !Task.isCancelled,
               state.activeLibraryGeneration == expectedGen,
               !state.isSwitchingLibrary {
                state.manualPlaylists = manuals
            }
            if let smarts = try? await targetDB.fetchSmartPlaylists(),
               !self.isTornDown,
               !Task.isCancelled,
               state.activeLibraryGeneration == expectedGen,
               !state.isSwitchingLibrary {
                state.smartPlaylists = smarts
            }
            guard !self.isTornDown, !Task.isCancelled, state.activeLibraryGeneration == expectedGen, !state.isSwitchingLibrary else { return }
            await state.reloadTracksFromDatabase()
            guard !self.isTornDown, !Task.isCancelled, state.activeLibraryGeneration == expectedGen, !state.isSwitchingLibrary else { return }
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

    private final class WeakDatabaseBox {
        weak var database: LibraryDatabase?
        init(_ database: LibraryDatabase) {
            self.database = database
        }
    }

    private static var entries: [ObjectIdentifier: WeakBox] = [:]
    private static var strongRetention: [ObjectIdentifier: MacIPhoneSyncController] = [:]
    /// Controllers currently draining in `retireForLibrarySwitch()` so callers never recreate a replacement mid-teardown (H6b).
    private static var tearingDownControllers: [ObjectIdentifier: MacIPhoneSyncController] = [:]
    /// Weakly tracks retired/tearing-down databases until deallocation so a closed DB can never get a replacement server.
    private static var retiredDatabases: [ObjectIdentifier: WeakDatabaseBox] = [:]

    /// Optional in-memory PSK store override for headless unit tests without Keychain entitlements.
    internal static var pskStoreOverrideForTesting: (any SyncPSKStore)? = nil

    static func controller(for appState: AppState) -> MacIPhoneSyncController {
        let rootState = appState.primaryState ?? appState
        let key = ObjectIdentifier(rootState.database)
        pruneDeadDatabases()
        if let retiring = tearingDownControllers[key] {
            return retiring
        }
        let pskStore = pskStoreOverrideForTesting ?? SyncKeychainStore(service: rootState.phoneSyncIdentity.keychainService)
        if retiredDatabases[key]?.database != nil || rootState.isSwitchingLibrary {
            return MacIPhoneSyncController(appState: rootState, pskStore: pskStore, retiredInert: true)
        }
        if let existing = entries[key]?.controller {
            return existing
        }
        let created = MacIPhoneSyncController(appState: rootState, pskStore: pskStore)
        entries[key] = WeakBox(controller: created, database: rootState.database)
        strongRetention[key] = created
        Task { @MainActor in
            await created.startAutomaticallyIfPaired()
        }
        return created
    }

    static func teardown(for database: LibraryDatabase) {
        let key = ObjectIdentifier(database)
        retiredDatabases[key] = WeakDatabaseBox(database)
        let existing = strongRetention.removeValue(forKey: key)
        entries.removeValue(forKey: key)
        if let existing {
            tearingDownControllers[key] = existing
            Task { @MainActor in
                await existing.retireForLibrarySwitch()
                tearingDownControllers.removeValue(forKey: key)
            }
        }
    }

    static func teardownAndAwait(for database: LibraryDatabase) async {
        let key = ObjectIdentifier(database)
        // H6b: Mark DB retired AND retain the stopping controller BEFORE suspending so neither
        // `DevicesSyncHubView` nor any background task can recreate or restart a server for `database`!
        retiredDatabases[key] = WeakDatabaseBox(database)
        let existing = strongRetention.removeValue(forKey: key)
        entries.removeValue(forKey: key)
        if let existing {
            tearingDownControllers[key] = existing
            defer { tearingDownControllers.removeValue(forKey: key) }
            await existing.retireForLibrarySwitch()
        }
    }

    static func restoreEligibility(for database: LibraryDatabase) {
        let key = ObjectIdentifier(database)
        retiredDatabases.removeValue(forKey: key)
    }

    static func hasActiveController(for database: LibraryDatabase) -> Bool {
        let key = ObjectIdentifier(database)
        return strongRetention[key] != nil || entries[key]?.controller != nil
    }

    private static func pruneDeadDatabases() {
        let deadKeys = entries.compactMap { $0.value.database == nil ? $0.key : nil }
        for key in deadKeys {
            entries.removeValue(forKey: key)
            if let ctrl = strongRetention.removeValue(forKey: key) {
                Task { @MainActor in
                    await ctrl.retireForLibrarySwitch()
                }
            }
        }
        let deadRetiredKeys = retiredDatabases.compactMap { $0.value.database == nil ? $0.key : nil }
        for key in deadRetiredKeys {
            retiredDatabases.removeValue(forKey: key)
        }
    }
}

// MARK: - AppState Extension

/// Who this Mac is for a phone, and where it keeps the keys of paired devices.
struct PhoneSyncIdentity: Equatable {
    let stateDirectory: URL
    let keychainService: String
    /// `nil` for the name of the Mac.
    let displayName: String?

    /// More than 63 bytes do not fit into the name of a network service. The library stays readable beside a Mac with a
    /// long name, because it is what tells the two apart on the phone.
    static func displayName(mac: String, library: String) -> String? {
        guard !library.isEmpty else { return nil }
        let room = 63 - " ()".utf8.count
        var mac = mac, library = library
        while !mac.isEmpty, mac.utf8.count > max(room / 2, room - library.utf8.count) { mac.removeLast() }
        while !library.isEmpty, mac.utf8.count + library.utf8.count > room { library.removeLast() }
        return "\(mac) (\(library))"
    }
}

extension AppState {
    /// Every library is a Mac of its own for the phone. With one identity for all of them, the plays, ratings and edits made
    /// on the phone went to whichever library was open, and were lost when their songs were in another one.
    var phoneSyncIdentity: PhoneSyncIdentity {
        let folder = appDataDirectory.appendingPathComponent("SyncState", isDirectory: true)
        guard activeLibraryDirectory.standardizedFileURL.path != appDataDirectory.standardizedFileURL.path,
              let library = activeLibraryEntry else {
            return PhoneSyncIdentity(stateDirectory: folder, keychainService: SyncKeychainStore.defaultService, displayName: nil)
        }
        return PhoneSyncIdentity(
            stateDirectory: folder.appendingPathComponent("Libraries/\(library.id.uuidString)", isDirectory: true),
            keychainService: "\(SyncKeychainStore.defaultService).\(library.id.uuidString)",
            displayName: PhoneSyncIdentity.displayName(mac: Host.current().localizedName ?? "SonoKeep Mac", library: library.name)
        )
    }
}

public extension AppState {
    /// Shared Mac iPhone/iPad Wi-Fi Sync controller bound to this `AppState`'s `LibraryDatabase`.
    var iPhoneSyncController: MacIPhoneSyncController {
        MacIPhoneSyncControllerRegistry.controller(for: self)
    }

    /// Stops and detaches any retained iPhone/iPad Wi-Fi Sync server bound to `database` before closing it (H6).
    func teardownIPhoneSyncServer(for database: LibraryDatabase) async {
        await MacIPhoneSyncControllerRegistry.teardownAndAwait(for: database)
        setCompanionSyncActive(false)
    }

    /// Installs or clears an in-memory `SyncPSKStore` for headless unit tests without macOS Keychain entitlements.
    static func setIPhoneSyncPSKStoreForTesting(_ store: (any SyncPSKStore)?) {
        MacIPhoneSyncControllerRegistry.pskStoreOverrideForTesting = store
    }

    /// Restores Wi-Fi Sync controller eligibility for `database` when a library switch fails late and rolls back (H6b).
    func restoreIPhoneSyncServerEligibility(for database: LibraryDatabase) {
        MacIPhoneSyncControllerRegistry.restoreEligibility(for: database)
    }

    /// Returns true if an iPhone/iPad Wi-Fi Sync controller is currently retained for `database`.
    func hasRetainedIPhoneSyncController(for database: LibraryDatabase) -> Bool {
        MacIPhoneSyncControllerRegistry.hasActiveController(for: database)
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
        guard !isSwitchingLibrary else { return false }

        let startGen = self.activeLibraryGeneration
        let targetDB = self.database
        let activePolicy = preferences.tagWritePolicy
        let ok = await commitTagEdits(
            updatedTracks: tracksToCommit,
            operationName: String(localized: "iPhone Sync Tag Edit")
        )
        guard ok, self.activeLibraryGeneration == startGen, !isSwitchingLibrary else { return false }

        // If Safe Tag Writing rewrote audio files on disk, backfill the updated file SHA-256 into the originating SQLite DB.
        if activePolicy == .canWriteTags {
            guard beginWriteOperation() else { return false }
            defer { endWriteOperation() }
            for track in tracksToCommit where track.cueSheetPath == nil && track.cueTrackNumber == nil {
                guard self.activeLibraryGeneration == startGen else { break }
                let url = URL(fileURLWithPath: track.filePath)
                if let updatedHash = try? SyncSHA256.hashFile(at: url) {
                    try? await targetDB.updateTrackContentSHA256(trackID: track.id, sha256: updatedHash)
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
            name: String(localized: "Your iPhone"),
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
