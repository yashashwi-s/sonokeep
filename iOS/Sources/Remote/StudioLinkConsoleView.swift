import SwiftUI
import SonoKeepCore
import SonoKeepSync

/// Isolated 30 Hz live meter publisher so high-frequency VU/LUFS/time updates
/// only invalidate meter-reading cards rather than the entire Studio Link or Remote view hierarchy.
@MainActor
public final class StudioLinkMetersState: ObservableObject {
    @Published public fileprivate(set) var payload: StudioLinkMeterPayload = StudioLinkMeterPayload()
    public init() {}
}

/// Persistent `@MainActor` controller managing an encrypted SKS2 TLS-PSK Studio Link connection
/// to a paired Mac (`SyncClientSession`) with viewer- and scene-gated 30 Hz live meter polling,
/// real Mac HAL output selection (`uid`/`name`), confirmed EQ bypass toggle, and exact cross-device handoff.
@MainActor
public final class StudioLinkSessionController: ObservableObject {
    public static let shared = StudioLinkSessionController()

    public enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected(peerID: String, peerName: String)
        case failed(String)

        public var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    public let metersState = StudioLinkMetersState()

    /// Non-`@Published` accessor backed by `metersState` so 30 Hz frames never trigger broad invalidation on this controller.
    public var meters: StudioLinkMeterPayload {
        metersState.payload
    }

    @Published public private(set) var connectionState: ConnectionState = .disconnected
    @Published public private(set) var selectedPeerID: String?
    @Published public private(set) var eqBypassed: Bool = false
    /// Strictly populated from live `StudioLinkMeterPayload.availableOutputs` reported by the paired Mac.
    @Published public private(set) var availableOutputDevices: [StudioLinkOutputDevice] = []
    @Published public private(set) var currentOutputUID: String?
    @Published public private(set) var lastError: String?
    @Published public private(set) var handoffStatus: String?
    @Published public private(set) var isHandingOff: Bool = false
    @Published public private(set) var activeViewerTokens: Set<UUID> = []
    @Published public private(set) var activeSceneViewerTokens: Set<UUID> = []

    /// Count of distinct active console viewer tokens.
    public var activeViewers: Int {
        activeViewerTokens.count
    }

    /// True when at least one registered viewer is in an `.active` scene (or global fallback is active when no viewers are registered).
    public var isSceneActive: Bool {
        if activeViewerTokens.isEmpty {
            return legacySceneActive
        }
        return !activeSceneViewerTokens.isEmpty
    }

    private static let legacyDefaultViewerID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    private var legacySceneActive: Bool = true
    private var session: SyncClientSession?
    private var meterPollTask: Task<Void, Never>?
    private var connectionGeneration: UInt64 = 0

    /// The Mac that is being connected to at this moment.
    public func isConnecting(to peerID: String) -> Bool {
        connectionState == .connecting && selectedPeerID == peerID
    }

    public var isPollingActive: Bool {
        session != nil && connectionState.isConnected && !activeViewerTokens.isEmpty && !activeSceneViewerTokens.isEmpty
    }

    public init() {}

    // MARK: - Viewer & Scene Lifecycle (M3)

    /// Registers a distinct viewer token so 30 Hz polling runs while at least one active scene observes telemetry.
    public func beginViewing(viewerID: UUID, scenePhase: ScenePhase = .active) {
        activeViewerTokens.insert(viewerID)
        if scenePhase == .active {
            activeSceneViewerTokens.insert(viewerID)
        } else {
            activeSceneViewerTokens.remove(viewerID)
        }
        updateMeterPollingState()
    }

    /// Unregisters a viewer token on `.onDisappear`; idempotent across duplicate SwiftUI transitions.
    public func endViewing(viewerID: UUID) {
        activeViewerTokens.remove(viewerID)
        activeSceneViewerTokens.remove(viewerID)
        updateMeterPollingState()
    }

    /// Updates scene phase for a specific viewer token so backgrounding one iPad window never kills another window's polling.
    public func setScenePhase(_ phase: ScenePhase, for viewerID: UUID) {
        guard activeViewerTokens.contains(viewerID) else { return }
        if phase == .active {
            activeSceneViewerTokens.insert(viewerID)
        } else {
            activeSceneViewerTokens.remove(viewerID)
        }
        updateMeterPollingState()
    }

    /// Legacy convenience overload using a single default viewer token.
    public func beginViewing() {
        beginViewing(viewerID: Self.legacyDefaultViewerID, scenePhase: legacySceneActive ? .active : .background)
    }

    /// Legacy convenience overload unregistering the default viewer token.
    public func endViewing() {
        endViewing(viewerID: Self.legacyDefaultViewerID)
    }

    /// Legacy convenience overload updating scene phase for the default viewer token.
    public func setScenePhase(_ phase: ScenePhase) {
        legacySceneActive = (phase == .active)
        if activeViewerTokens.contains(Self.legacyDefaultViewerID) {
            setScenePhase(phase, for: Self.legacyDefaultViewerID)
        } else {
            objectWillChange.send()
            updateMeterPollingState()
        }
    }

    internal func setHandingOffForTesting(_ value: Bool, status: String? = nil) {
        isHandingOff = value
        if let status { handoffStatus = status }
    }

    // MARK: - Connection Management

    public func connect(peer: SyncPeerRecord, using syncManager: MobileSyncManager) async {
        disconnect()
        selectedPeerID = peer.peerID
        lastError = nil
        handoffStatus = nil

        guard let newSession = syncManager.makeStudioLinkSession(forPeerID: peer.peerID) else {
            let message = String(localized: "\(peer.displayName) is not in range. Open SonoKeep on your Mac on the same Wi-Fi network.")
            connectionState = .failed(message)
            lastError = message
            return
        }

        connectionState = .connecting
        connectionGeneration &+= 1
        let gen = connectionGeneration

        do {
            try await newSession.connect(timeoutSeconds: 8.0)
            guard connectionGeneration == gen else {
                await newSession.disconnect()
                return
            }
            self.session = newSession
            connectionState = .connected(peerID: peer.peerID, peerName: peer.displayName)

            if let initial = try? await newSession.requestStudioLinkMeters() {
                guard connectionGeneration == gen else { return }
                applyIncomingMeters(initial)
            }
            guard connectionGeneration == gen else { return }
            updateMeterPollingState()
        } catch {
            await newSession.disconnect()
            guard connectionGeneration == gen else { return }
            let message = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not connect to \(peer.displayName)."),
                nearbyDevice: true
            )
            connectionState = .failed(message)
            lastError = message
        }
    }

    /// "Requesting queue from Mac…" would stay for good: the answer to a connection that has ended is thrown away.
    private func forgetRunningHandoff() {
        if isHandingOff { handoffStatus = nil }
    }

    public func disconnect() {
        forgetRunningHandoff()
        connectionGeneration &+= 1
        meterPollTask?.cancel()
        meterPollTask = nil
        if let existing = session {
            session = nil
            Task { await existing.disconnect() }
        }
        availableOutputDevices = []
        currentOutputUID = nil
        eqBypassed = false
        // The next Mac must not show the song of this one until its own first answer.
        metersState.payload = StudioLinkMeterPayload()
        lastError = nil
        connectionState = .disconnected
    }

    // MARK: - Control Commands (H10: Real UID & Explicit Ack Verification)

    @discardableResult
    public func sendControl(_ command: StudioLinkControlCommand) async -> StudioLinkControlAck? {
        guard let session else { return nil }
        let gen = connectionGeneration
        do {
            let updated = try await session.sendStudioLinkControl(command)
            guard connectionGeneration == gen else { return nil }
            let ack = updated.controlAck ?? StudioLinkControlAck(accepted: true)
            if !ack.accepted {
                lastError = ack.errorMessage ?? String(localized: "Your Mac could not do this. Try again.")
                if Self.hasTelemetryData(updated) {
                    applyIncomingMeters(updated)
                }
                return ack
            }

            lastError = nil
            if Self.hasTelemetryData(updated) {
                applyIncomingMeters(updated)
            } else if let refreshed = try? await session.requestStudioLinkMeters() {
                guard connectionGeneration == gen else { return ack }
                applyIncomingMeters(refreshed)
            }
            return ack
        } catch {
            guard connectionGeneration == gen else { return nil }
            guard !endIfConnectionIsLost(error, session: session, generation: gen) else { return nil }
            lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Your Mac didn’t answer. Try again."), nearbyDevice: true)
            return nil
        }
    }

    /// Requests the Mac's current queue & playhead over TLS-PSK and continues playback on this device,
    /// matching the active track by exact `(trackID, occurrenceIndex)` rather than array compaction offset.
    public func handOffFromMac(
        to playback: MobilePlaybackController,
        library: MobileLibraryStore,
        syncManager: MobileSyncManager
    ) async {
        guard !isHandingOff else { return }
        guard let session else { return }
        isHandingOff = true
        defer { isHandingOff = false }
        let gen = connectionGeneration
        handoffStatus = String(localized: "Requesting queue from Mac…")
        lastError = nil
        let request = playback.beginMusicRequest()
        do {
            let requestPayload = StudioLinkHandoffPayload(
                originDeviceName: syncManager.localDisplayName,
                queueTrackIDs: [],
                currentIndex: 0,
                positionSeconds: 0,
                isPlaying: false
            )
            let remote = try await session.sendStudioLinkHandoff(requestPayload)
            guard connectionGeneration == gen else { return }

            if let ack = remote.controlAck, !ack.accepted {
                let message = ack.errorMessage ?? String(localized: "Your Mac didn’t hand over its music. Check that something is in its queue, then try again.")
                lastError = message
                handoffStatus = nil
                return
            }

            guard let resolved = Self.resolveHandoffQueue(
                remoteTrackIDs: remote.queueTrackIDs,
                remoteCurrentIndex: remote.currentIndex,
                resolveTrack: { id in
                    guard let track = library.track(by: id), !track.isOffline, !track.isCorrupt else {
                        return nil
                    }
                    return track
                }
            ) else {
                handoffStatus = String(localized: "None of the songs in your Mac’s queue are on this device. Sync them first in Mac Sync.")
                return
            }

            // The Mac answered late, and other music was started here meanwhile. The Mac then goes on playing.
            guard playback.isNewest(request) else {
                handoffStatus = nil
                return
            }

            let startSeconds = (resolved.activeTrackMatched && remote.positionSeconds > 0.5)
                ? remote.positionSeconds
                : 0.0
            await playback.play(
                tracks: resolved.tracks,
                startingAt: resolved.activeIndex,
                sourceLabel: remote.originDeviceName.isEmpty ? String(localized: "Mac Handoff") : remote.originDeviceName,
                elapsedSeconds: startSeconds,
                startPaused: !remote.isPlaying
            )
            guard connectionGeneration == gen else { return }

            // The file can be missing here. The Mac then goes on playing.
            if remote.isPlaying, !playback.isPlaying, let problem = playback.lastPlaybackError {
                lastError = problem
                handoffStatus = nil
                return
            }

            if remote.isPlaying {
                // Pause Mac only AFTER this device has accepted and started the handed-off queue.
                _ = try? await session.sendStudioLinkControl(StudioLinkControlCommand(action: .pause))
            }

            let sourceName = remote.originDeviceName.isEmpty ? "Mac" : remote.originDeviceName
            if resolved.activeTrackMatched {
                handoffStatus = String(localized: "Handed off \(countText(resolved.tracks.count, "track")) from \(sourceName).")
            } else {
                handoffStatus = String(localized: "Active track from \(sourceName) isn't synced here; loaded \(resolved.tracks.count) available tracks.")
            }
        } catch {
            guard connectionGeneration == gen else { return }
            handoffStatus = nil
            guard !endIfConnectionIsLost(error, session: session, generation: gen) else { return }
            lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "The music could not be moved from your Mac to this device. Try again."), nearbyDevice: true)
        }
    }

    /// Sends this device's active queue, playhead, and playback state to the connected Mac over TLS-PSK.
    /// Requires explicit `ack.accepted == true` from Mac BEFORE pausing local playback.
    public func sendQueueToMac(
        from playback: MobilePlaybackController,
        syncManager: MobileSyncManager
    ) async {
        guard !isHandingOff else { return }
        guard let session else { return }
        guard !playback.queue.isEmpty else {
            handoffStatus = String(localized: "The queue on this device is empty. Play something first.")
            return
        }
        isHandingOff = true
        defer { isHandingOff = false }
        let gen = connectionGeneration
        let initialTrackID = playback.currentTrack?.id
        let initialWasPlaying = playback.isPlaying
        handoffStatus = String(localized: "Sending queue to Mac…")
        lastError = nil
        let clampedIndex = max(0, min(playback.queue.count - 1, playback.currentQueueIndex))
        let albumKey = playback.currentTrack.map { AlbumGrouper.canonicalAlbumKey(for: $0) }
        let payload = StudioLinkHandoffPayload(
            originDeviceName: syncManager.localDisplayName,
            queueTrackIDs: playback.queue.map(\.id),
            currentIndex: clampedIndex,
            positionSeconds: playback.currentTime,
            isPlaying: initialWasPlaying,
            albumSessionAlbumKey: albumKey,
            capturedAt: Date()
        )
        do {
            let ack = try await session.sendStudioLinkHandoffAck(payload)
            guard connectionGeneration == gen else { return }
            guard ack.accepted else {
                let message = ack.errorMessage ?? String(localized: "Mac could not accept the playback handoff.")
                lastError = message
                handoffStatus = message
                return
            }
            if initialWasPlaying && playback.isPlaying && playback.currentTrack?.id == initialTrackID {
                playback.pausePlayback()
            }
            handoffStatus = String(localized: "Sent \(countText(payload.queueTrackIDs.count, "track")) to Mac.")
        } catch {
            guard connectionGeneration == gen else { return }
            handoffStatus = nil
            guard !endIfConnectionIsLost(error, session: session, generation: gen) else { return }
            lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not send queue to Mac."), nearbyDevice: true)
        }
    }

    /// Resolves a remote handoff queue to locally available tracks and maps the active playhead by
    /// exact `(trackID, occurrenceIndex)` rather than indexing into a compacted array.
    public nonisolated static func resolveHandoffQueue(
        remoteTrackIDs: [UUID],
        remoteCurrentIndex: Int,
        resolveTrack: (UUID) -> Track?
    ) -> (tracks: [Track], activeIndex: Int, activeTrackMatched: Bool)? {
        guard !remoteTrackIDs.isEmpty else { return nil }
        let clampedRemoteIndex = max(0, min(remoteTrackIDs.count - 1, remoteCurrentIndex))
        let targetTrackID = remoteTrackIDs[clampedRemoteIndex]

        var targetOccurrence = 0
        for idx in 0..<clampedRemoteIndex where remoteTrackIDs[idx] == targetTrackID {
            targetOccurrence += 1
        }

        var resolvedTracks: [Track] = []
        resolvedTracks.reserveCapacity(remoteTrackIDs.count)
        var seenTargetOccurrences = 0
        var matchedResolvedIndex: Int?

        for id in remoteTrackIDs {
            guard let track = resolveTrack(id) else { continue }
            let resolvedIdx = resolvedTracks.count
            resolvedTracks.append(track)
            if id == targetTrackID {
                if seenTargetOccurrences == targetOccurrence {
                    matchedResolvedIndex = resolvedIdx
                }
                seenTargetOccurrences += 1
            }
        }

        guard !resolvedTracks.isEmpty else { return nil }
        if let matchedResolvedIndex {
            return (tracks: resolvedTracks, activeIndex: matchedResolvedIndex, activeTrackMatched: true)
        }
        return (tracks: resolvedTracks, activeIndex: 0, activeTrackMatched: false)
    }

    // MARK: - Viewer & Scene Gated 30 Hz Polling Loop

    private func updateMeterPollingState() {
        if isPollingActive, let session {
            guard meterPollTask == nil else { return }
            start30HzMeterPolling(session: session, generation: connectionGeneration)
        } else {
            meterPollTask?.cancel()
            meterPollTask = nil
        }
    }

    private func start30HzMeterPolling(session: SyncClientSession, generation: UInt64) {
        meterPollTask?.cancel()
        meterPollTask = Task { @MainActor [weak self] in
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self,
                      self.connectionGeneration == generation,
                      self.isPollingActive else {
                    return
                }
                do {
                    let frame = try await session.requestStudioLinkMeters()
                    guard self.connectionGeneration == generation,
                          !Task.isCancelled,
                          self.isPollingActive else {
                        return
                    }
                    self.applyIncomingMeters(frame)
                    consecutiveErrors = 0
                    try? await Task.sleep(nanoseconds: 33_333_333) // 30 Hz
                } catch {
                    guard self.connectionGeneration == generation, !Task.isCancelled else { return }
                    consecutiveErrors += 1
                    if consecutiveErrors >= 10 {
                        self.handleFatalPollingFailure(for: session, generation: generation)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
    }

    /// Without the meters on screen nothing else notices that the Mac is gone, and every later press would fail too.
    /// An answer from the Mac, even a refusal, means that the connection works.
    private func endIfConnectionIsLost(_ error: any Error, session: SyncClientSession, generation: UInt64) -> Bool {
        if error is DecodingError || error is CancellationError { return false }
        if let error = error as? SyncTransferError {
            switch error {
            case .connectionClosed, .connectionFailed: break
            default: return false
            }
        }
        handleFatalPollingFailure(for: session, generation: generation)
        return true
    }

    private func handleFatalPollingFailure(for failedSession: SyncClientSession, generation: UInt64) {
        guard connectionGeneration == generation else { return }
        forgetRunningHandoff()
        connectionGeneration &+= 1
        meterPollTask?.cancel()
        meterPollTask = nil
        session = nil
        availableOutputDevices = []
        currentOutputUID = nil
        connectionState = .failed(String(localized: "Connection to Mac interrupted."))
        lastError = String(localized: "Connection to Mac interrupted.")
        Task { await failedSession.disconnect() }
    }

    private func applyIncomingMeters(_ frame: StudioLinkMeterPayload) {
        metersState.payload = frame
        if availableOutputDevices != frame.availableOutputs {
            availableOutputDevices = frame.availableOutputs
        }
        let resolvedUID = frame.currentOutputUID
            ?? frame.availableOutputs.first(where: { $0.isActive })?.uid
        if currentOutputUID != resolvedUID {
            currentOutputUID = resolvedUID
        }
        if eqBypassed != frame.isEQBypassed {
            eqBypassed = frame.isEQBypassed
        }
    }

    private static func hasTelemetryData(_ payload: StudioLinkMeterPayload) -> Bool {
        !payload.availableOutputs.isEmpty
            || !payload.outputDeviceName.isEmpty
            || !payload.trackTitle.isEmpty
            || payload.currentOutputUID != nil
            || payload.durationSeconds > 0
            || payload.isPlaying
            || payload.leftPeakdBFS > -119.5
            || payload.rightPeakdBFS > -119.5
    }
}

/// Wave N2 — Encrypted SKS2 TLS-PSK 30 Hz Live Mac Hi-Fi Console.
/// Displays dual VU/peak meters, Momentary/Short-Term/Integrated LUFS, phase correlation bar,
/// Signal Path & Bit-Perfect status, real Mac HAL output switcher, EQ bypass, and one-tap queue handoff.
public struct StudioLinkConsoleView: View {
    @ObservedObject private var console: StudioLinkSessionController
    @Environment(\.mobileSyncManager) private var syncManager
    @Environment(\.iPadSelectSidebarDestination) private var selectSidebar
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var macSyncLinkLabel: some View {
        Label("Mac Sync", systemImage: "laptopcomputer.and.iphone")
            .mobileButtonLabel()
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color, lineWidth: hairline))
            .contentShape(Rectangle())
    }

    @State private var viewerID = UUID()
    @State private var showingMacSync = false

    public init(console: StudioLinkSessionController = .shared) {
        self.console = console
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var criticalAlertColor: Color {
        palette.oxblood.color
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                connectionHeaderCard
                if console.connectionState.isConnected {
                    StudioLinkLiveTelemetrySection(
                        console: console,
                        metersState: console.metersState,
                        palette: palette,
                        hairline: hairline,
                        reduceMotion: reduceMotion
                    )
                    handoffCard
                }
            }
            .padding(16)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Studio Link Console")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingMacSync) {
            if let syncManager { MacSyncDetailView(syncManager: syncManager) }
        }
        .onAppear {
            console.beginViewing(viewerID: viewerID, scenePhase: scenePhase)
            syncManager?.beginDiscovery(for: viewerID)
        }
        .onDisappear {
            console.endViewing(viewerID: viewerID)
            syncManager?.endDiscovery(for: viewerID)
        }
        .onChange(of: scenePhase) { _, phase in
            console.setScenePhase(phase, for: viewerID)
        }
    }

    // MARK: - TLS-PSK Connection Card

    private func peerStatus(isActive: Bool, isConnecting: Bool, inRange: Bool) -> LocalizedStringKey {
        if isActive { return "Connected and encrypted" }
        if isConnecting { return "Connecting…" }
        return inRange ? "In range on Wi-Fi" : "Not discovered yet"
    }

    private var connectionHeaderCard: some View {
        consoleCard(
            title: String(localized: "ENCRYPTED CONNECTION"),
            trailing: console.connectionState.isConnected
                ? (console.isPollingActive ? String(localized: "LIVE") : String(localized: "PAUSED"))
                : String(localized: "STANDBY"),
            infoTitle: String(localized: "Encrypted Studio Link"),
            infoMessage: String(localized: "Pair with SonoKeep on your Mac in Mac Sync. Then you can control playback, see live meters, choose the output and move your music between devices. The connection is encrypted.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let syncManager {
                    FollowsMacSync(syncManager: syncManager) { pairedMacs(syncManager) }
                } else {
                    Text("Mac Sync is not ready. Close this page and open it again.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if let error = console.lastError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(criticalAlertColor)
                            .accessibilityHidden(true)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(criticalAlertColor)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(criticalAlertColor.opacity(0.55), lineWidth: hairline))
                }
            }
        }
    }

    @ViewBuilder
    private func pairedMacs(_ syncManager: MobileSyncManager) -> some View {
        if syncManager.pairedPeers.isEmpty {
            Text("No paired Mac yet. Pair in Mac Sync first.")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk.color)
            if let selectSidebar {
                Button { selectSidebar(.macSync) } label: { macSyncLinkLabel }
                    .buttonStyle(.plain)
            } else {
                // The page is opened below: pairing takes this button away, and a link would take its page along.
                Button { showingMacSync = true } label: { macSyncLinkLabel }
                    .buttonStyle(.plain)
            }
        } else {
            ForEach(syncManager.pairedPeers) { peer in
                let inRange = syncManager.isPeerInRange(peer.peerID)
                let isActivePeer: Bool = {
                    if case .connected(let id, _) = console.connectionState {
                        return id == peer.peerID
                    }
                    return false
                }()
                let isConnecting = console.isConnecting(to: peer.peerID)
                HStack(spacing: 10) {
                    Image(systemName: isActivePeer ? "lock.shield.fill" : "laptopcomputer")
                        .foregroundStyle(isActivePeer ? palette.celadonHigh.color : palette.secondaryInk.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(peer.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text(peerStatus(isActive: isActivePeer, isConnecting: isConnecting, inRange: inRange))
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    Spacer()
                    if isActivePeer {
                        Button("Disconnect") {
                            console.disconnect()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(criticalAlertColor.opacity(0.6), lineWidth: hairline))
                        .buttonStyle(.plain)
                    } else if isConnecting {
                        ProgressView()
                        Button("Cancel") {
                            console.disconnect()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                        .buttonStyle(.plain)
                    } else {
                        Button("Connect") {
                            Task { await console.connect(peer: peer, using: syncManager) }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.instrumentPaper.color)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 4))
                        .buttonStyle(.plain)
                        .disabled(console.connectionState == .connecting)
                    }
                }
            }
        }
    }

    // MARK: - One-Tap Handoff Card

    private var handoffCard: some View {
        consoleCard(
            title: String(localized: "PLAYBACK HANDOFF"),
            trailing: String(localized: "QUEUE + PLAYHEAD"),
            infoTitle: String(localized: "Playback Handoff"),
            infoMessage: String(localized: "Moves your queue and your place in the song between your Mac and this device.")
        ) {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        handOffFromMacButton
                        sendQueueToMacButton
                    }
                    VStack(spacing: 10) {
                        handOffFromMacButton
                        sendQueueToMacButton
                    }
                }

                if let handoffStatus = console.handoffStatus {
                    Text(handoffStatus)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    private var handOffFromMacButton: some View {
        Button {
            guard let playback, let library, let syncManager else { return }
            Task {
                await console.handOffFromMac(to: playback, library: library, syncManager: syncManager)
            }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Label("Hand Off to This Device", systemImage: "iphone.and.arrow.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.instrumentPaper.color)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
                .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(console.isHandingOff || playback == nil || library == nil || syncManager == nil)
    }

    private var sendQueueToMacButton: some View {
        Button {
            guard let playback, let syncManager else { return }
            Task {
                await console.sendQueueToMac(from: playback, syncManager: syncManager)
            }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Label("Send Queue to Mac", systemImage: "laptopcomputer")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.primaryInk.color, lineWidth: hairline))
        }
        .buttonStyle(.plain)
        .disabled(console.isHandingOff || playback == nil || syncManager == nil || (playback?.queue.isEmpty ?? true))
    }

    private func consoleCard<Content: View>(
        title: String,
        trailing: String,
        infoTitle: String? = nil,
        infoMessage: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        StudioLinkConsoleCard(
            title: title,
            trailing: trailing,
            infoTitle: infoTitle,
            infoMessage: infoMessage,
            palette: palette,
            hairline: hairline,
            content: content
        )
    }
}

/// Draws its content again when a Mac is found or paired. The environment only hands the manager over.
private struct FollowsMacSync<Content: View>: View {
    @ObservedObject var syncManager: MobileSyncManager
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content() }
    }
}

// MARK: - Isolated 30 Hz Live Telemetry Cards

private struct StudioLinkLiveTelemetrySection: View {
    @ObservedObject var console: StudioLinkSessionController
    @ObservedObject var metersState: StudioLinkMetersState
    let palette: WaveKReferencePalette
    let hairline: CGFloat
    let reduceMotion: Bool

    @State private var isScrubbing = false
    @State private var scrubbedSong: [String] = []
    @State private var draftSeekSeconds: Double = 0
    @State private var seekCommitToken: UUID?
    @State private var isDraggingVolume = false
    @State private var draftVolume: Double = 1.0
    @State private var volumeCommitToken: UUID?

    private var criticalAlertColor: Color {
        palette.oxblood.color
    }

    private var activeOutputDisplayName: String {
        if let uid = console.currentOutputUID,
           let matched = console.availableOutputDevices.first(where: { $0.uid == uid }) {
            return matched.name
        }
        if let active = console.availableOutputDevices.first(where: { $0.isActive }) {
            return active.name
        }
        return metersState.payload.outputDeviceName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            nowPlayingAndTransportCard
            liveVUMetersCard
            loudnessAndPhaseCard
            signalPathAndHALCard
        }
        .onAppear {
            if !isDraggingVolume, volumeCommitToken == nil {
                draftVolume = metersState.payload.volumeLinear
            }
        }
        .onChange(of: console.connectionState) { _, state in
            if !state.isConnected {
                isScrubbing = false
                seekCommitToken = nil
                isDraggingVolume = false
                volumeCommitToken = nil
            }
        }
        .onChange(of: metersState.payload.volumeLinear) { _, nextVolume in
            guard !isDraggingVolume, volumeCommitToken == nil else { return }
            draftVolume = nextVolume
        }
    }

    // MARK: - Now Playing & Interactive Transport

    private var nowPlayingAndTransportCard: some View {
        let m = metersState.payload
        let duration = max(1.0, m.durationSeconds)
        let displayedTime = (isScrubbing || seekCommitToken != nil)
            ? draftSeekSeconds
            : min(duration, max(0, m.currentTimeSeconds))

        return consoleCard(
            title: String(localized: "MAC TRANSPORT"),
            trailing: m.isPlaying ? String(localized: "PLAYING") : String(localized: "PAUSED")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.trackTitle.isEmpty ? String(localized: "Not Playing") : m.trackTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(m.albumName.isEmpty ? m.artistName : "\(m.artistName) · \(m.albumName)")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk.color)
                        .lineLimit(1)
                }

                if m.durationSeconds > 1 {
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { displayedTime },
                                set: { draftSeekSeconds = $0 }
                            ),
                            in: 0...duration
                        ) { editing in
                            isScrubbing = editing
                            if editing {
                                seekCommitToken = nil
                                draftSeekSeconds = m.currentTimeSeconds
                                scrubbedSong = shownSong
                            } else if scrubbedSong == shownSong {
                                // Otherwise the Mac went on to the next song under the finger.
                                commitSeek(draftSeekSeconds)
                            }
                        }
                        .tint(palette.primaryInk.color)
                        .accessibilityLabel("Mac playback position")
                        .accessibilityValue("\(MobileLibraryFormatting.trackDuration(displayedTime)) of \(MobileLibraryFormatting.trackDuration(duration))")
                        .accessibilityAdjustableAction { direction in
                            let delta: Double = direction == .increment ? 15.0 : -15.0
                            let target = min(duration, max(0.0, displayedTime + delta))
                            commitSeek(target)
                        }

                        HStack {
                            Text(MobileLibraryFormatting.trackDuration(displayedTime))
                            Spacer()
                            Text("−\(MobileLibraryFormatting.trackDuration(max(0, duration - displayedTime)))")
                        }
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk.color)
                    }
                }

                HStack(spacing: 14) {
                    transportButton(icon: "backward.fill", label: String(localized: "Previous")) {
                        _ = await console.sendControl(StudioLinkControlCommand(action: .previous))
                    }
                    transportButton(icon: m.isPlaying ? "pause.fill" : "play.fill", label: m.isPlaying ? String(localized: "Pause") : String(localized: "Play"), prominent: true) {
                        _ = await console.sendControl(StudioLinkControlCommand(action: .togglePlayPause))
                    }
                    transportButton(icon: "forward.fill", label: String(localized: "Next")) {
                        _ = await console.sendControl(StudioLinkControlCommand(action: .next))
                    }
                    transportButton(icon: "stop.fill", label: String(localized: "Stop")) {
                        _ = await console.sendControl(StudioLinkControlCommand(action: .stop))
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                    Slider(value: $draftVolume, in: 0...1) { editing in
                        isDraggingVolume = editing
                        if editing {
                            volumeCommitToken = nil
                        } else {
                            commitVolume(draftVolume)
                        }
                    }
                    .tint(palette.steelReference.color)
                    .accessibilityLabel("Mac master volume")
                    .accessibilityValue("\(Int((draftVolume * 100).rounded())) percent")
                    .accessibilityAdjustableAction { direction in
                        let delta: Double = direction == .increment ? 0.05 : -0.05
                        commitVolume(draftVolume + delta)
                    }
                    Text("\(Int((draftVolume * 100).rounded()))%")
                        .font(.system(.caption2, design: .monospaced))
                        .frame(width: 38, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - 30 Hz Dual VU & Peak Bars

    private var liveVUMetersCard: some View {
        let m = metersState.payload
        return consoleCard(
            title: String(localized: "LIVE METERS"),
            trailing: m.clippedSampleCount > 0 ? String(localized: "CLIP \(m.clippedSampleCount)") : String(localized: "HEADROOM OK")
        ) {
            VStack(alignment: .leading, spacing: 10) {
                channelMeterBar(label: "L", rmsDB: m.leftRMSdBFS, peakDB: m.leftPeakdBFS)
                channelMeterBar(label: "R", rmsDB: m.rightRMSdBFS, peakDB: m.rightPeakdBFS)

                HStack {
                    Text("−48")
                    Spacer()
                    Text("−24")
                    Spacer()
                    Text("−12")
                    Spacer()
                    Text("−6")
                    Spacer()
                    Text("0 dBFS")
                }
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            }
        }
    }

    private func channelMeterBar(label: String, rmsDB: Double, peakDB: Double) -> some View {
        let rmsFrac = normalizedDB(rmsDB)
        let peakFrac = normalizedDB(peakDB)
        let hot = peakDB >= -0.5

        return HStack(spacing: 8) {
            Text(label)
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .frame(width: 14)

            Canvas { ctx, size in
                let trackRect = CGRect(origin: .zero, size: size)
                ctx.fill(Path(roundedRect: trackRect, cornerRadius: 2), with: .color(palette.steelReference.color.opacity(0.18)))

                let fillW = size.width * rmsFrac
                if fillW > 0 {
                    let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
                    ctx.fill(Path(roundedRect: fillRect, cornerRadius: 2), with: .color(hot ? criticalAlertColor : palette.celadonHigh.color))
                }

                let peakX = min(size.width - 2, max(0, size.width * peakFrac))
                let peakRect = CGRect(x: peakX, y: 0, width: 2.5, height: size.height)
                ctx.fill(Path(peakRect), with: .color(hot ? criticalAlertColor : palette.primaryInk.color))
            }
            .frame(height: 14)

            Text(peakDB > -95 ? shownNumber("%+.1f", peakDB) : "−∞")
                .font(.system(.caption2, design: .monospaced))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(hot ? criticalAlertColor : palette.secondaryInk.color)
        }
    }

    // MARK: - LUFS & Stereo Phase Correlation

    private var loudnessAndPhaseCard: some View {
        let m = metersState.payload
        let corr = max(-1.0, min(1.0, m.correlation.isFinite ? m.correlation : 0.0))

        return consoleCard(
            title: String(localized: "EBU R128 LOUDNESS & CORRELATION"),
            trailing: shownNumber("Φ %+.2f", corr)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    lufsCell(String(localized: "MOMENTARY"), value: m.momentaryLUFS)
                    lufsCell(String(localized: "SHORT-TERM"), value: m.shortTermLUFS)
                    lufsCell(String(localized: "INTEGRATED"), value: m.integratedLUFS)
                }

                VStack(alignment: .leading, spacing: 4) {
                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let mid = w * 0.5
                        let pos = w * ((corr + 1.0) * 0.5)
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(palette.steelReference.color.opacity(0.18))
                            Rectangle()
                                .fill(palette.steelReference.color.opacity(0.5))
                                .frame(width: 1)
                                .offset(x: mid)
                            Rectangle()
                                .fill(corr < 0 ? criticalAlertColor : palette.celadonHigh.color)
                                .frame(width: max(3, abs(pos - mid)), height: 10)
                                .offset(x: min(mid, pos))
                        }
                    }
                    .frame(height: 10)

                    HStack {
                        Text("−1 Out of Phase")
                        Spacer()
                        Text("0")
                        Spacer()
                        Text("+1 Mono")
                    }
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    // MARK: - Signal Path, HAL Output Switcher & EQ Bypass

    private var signalPathAndHALCard: some View {
        let m = metersState.payload
        let rateStr = m.sampleRateHz >= 1_000
            ? MobilePlaybackTelemetry.formatRate(m.sampleRateHz)
            : "\(Int(m.sampleRateHz)) Hz"

        return consoleCard(
            title: String(localized: "SIGNAL PATH & OUTPUT"),
            trailing: m.isBitPerfect ? String(localized: "BIT-PERFECT") : String(localized: "NOT BIT-PERFECT")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(m.isBitPerfect ? palette.celadonHigh.color : palette.terracottaLow.color)
                        .frame(width: 8, height: 8)
                    Text("\(m.bitDepth > 0 ? "\(m.bitDepth)-bit / " : "")\(rateStr) · \(activeOutputDisplayName.isEmpty ? String(localized: "Mac Output") : activeOutputDisplayName)")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                }

                // HAL Device Switcher populated strictly from Mac-advertised `availableOutputs` (uid, name).
                if console.availableOutputDevices.isEmpty {
                    HStack {
                        Label("Mac Output", systemImage: "hifispeaker.2")
                            .font(.subheadline)
                        Spacer()
                        Text("No Mac outputs reported")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    .padding(10)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.35), lineWidth: hairline))
                } else {
                    Menu {
                        ForEach(console.availableOutputDevices, id: \.uid) { device in
                            let isSelected = device.isActive || device.uid == console.currentOutputUID
                            Button {
                                Task {
                                    _ = await console.sendControl(
                                        StudioLinkControlCommand(action: .selectOutputDevice, stringValue: device.uid)
                                    )
                                }
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Label(device.name, systemImage: isSelected ? "checkmark" : "hifispeaker")
                            }
                        }
                    } label: {
                        HStack {
                            Label("Mac Output", systemImage: "hifispeaker.2")
                                .font(.subheadline)
                            Spacer()
                            Text(activeOutputDisplayName.isEmpty ? String(localized: "Select Output") : activeOutputDisplayName)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.secondaryInk.color)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk.color)
                        }
                        .padding(10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    Task {
                        _ = await console.sendControl(StudioLinkControlCommand(action: .toggleEQBypass))
                    }
                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                } label: {
                    HStack {
                        Label(console.eqBypassed ? "Mac EQ Bypassed" : "Toggle Mac EQ Bypass", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(console.eqBypassed ? "BYPASSED" : "ACTIVE")
                            .font(.system(.caption2, design: .monospaced, weight: .bold))
                            .foregroundStyle(console.eqBypassed ? palette.terracottaLow.color : palette.celadonHigh.color)
                    }
                    .padding(10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Helpers

    /// The Mac tells the console names only, no ID.
    private var shownSong: [String] {
        let song = metersState.payload
        return [song.trackTitle, song.artistName, song.albumName]
    }

    private func commitSeek(_ target: Double) {
        let clamped = max(0.0, target)
        let token = UUID()
        seekCommitToken = token
        draftSeekSeconds = clamped
        Task {
            _ = await console.sendControl(StudioLinkControlCommand(action: .seek, doubleValue: clamped))
            if seekCommitToken == token {
                seekCommitToken = nil
            }
        }
    }

    private func commitVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        let token = UUID()
        volumeCommitToken = token
        draftVolume = clamped
        Task {
            _ = await console.sendControl(StudioLinkControlCommand(action: .setVolume, doubleValue: clamped))
            if volumeCommitToken == token {
                volumeCommitToken = nil
                if !isDraggingVolume {
                    draftVolume = metersState.payload.volumeLinear
                }
            }
        }
    }

    private func transportButton(
        icon: String,
        label: String,
        prominent: Bool = false,
        action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Image(systemName: icon)
                .font(.system(size: prominent ? 22 : 17, weight: .semibold))
                .foregroundStyle(prominent ? palette.instrumentPaper.color : palette.primaryInk.color)
                .frame(width: prominent ? 56 : 48, height: 48)
                .contentShape(Rectangle())
                .background(prominent ? palette.primaryInk.color : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.steelReference.color.opacity(prominent ? 0 : 0.5), lineWidth: hairline)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func lufsCell(_ label: String, value: Double) -> some View {
        let valid = value.isFinite && value > -69.5
        return VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            Text(valid ? shownNumber("%.1f LUFS", value) : "— LUFS")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline))
    }

    private func normalizedDB(_ db: Double) -> CGFloat {
        guard db.isFinite else { return 0 }
        let clamped = max(-48.0, min(0.0, db))
        return CGFloat((clamped + 48.0) / 48.0)
    }

    private func consoleCard<Content: View>(
        title: String,
        trailing: String,
        infoTitle: String? = nil,
        infoMessage: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        StudioLinkConsoleCard(
            title: title,
            trailing: trailing,
            infoTitle: infoTitle,
            infoMessage: infoMessage,
            palette: palette,
            hairline: hairline,
            content: content
        )
    }
}

private struct StudioLinkConsoleCard<Content: View>: View {
    let title: String
    let trailing: String
    let infoTitle: String?
    let infoMessage: String?
    let palette: WaveKReferencePalette
    let hairline: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MobileInstrumentCardHeader(title: title, trailing: trailing, infoTitle: infoTitle,
                                       infoMessage: infoMessage, secondaryInk: palette.secondaryInk.color)
            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }
}
