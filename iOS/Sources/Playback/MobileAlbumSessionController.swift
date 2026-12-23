import Foundation
import SwiftUI
import SonoKeepCore

/// Coordinates Wave L3 Album Sessions ("Sides" and "Heard in Full") on iPhone and iPad.
///
/// Owns an active `AlbumSessionTracker`, locks shuffle/crossfade/skip-silence/repeat off during
/// a session, restores the listener's exact prior playback options on exit, surfaces live side
/// glance metadata for stages/StandBy/Live Activity, and persists completed sessions to SQLite.
@MainActor
public final class MobileAlbumSessionController: ObservableObject {
    public private(set) var activeTracker: AlbumSessionTracker?
    @Published public private(set) var isSessionActive: Bool = false
    @Published public private(set) var activePlan: AlbumSessionPlan?
    @Published public private(set) var currentSide: AlbumSide?
    @Published public private(set) var sessionSideLabel: String?
    @Published public private(set) var sideRemainingSeconds: Double?
    @Published public private(set) var isAtSideTail: Bool = false
    @Published public private(set) var pendingSideBreakLabel: String?
    @Published public private(set) var lastCompletedRecord: AlbumSessionRecord?

    @Published public var pauseBetweenSides: Bool = false {
        didSet {
            guard pauseBetweenSides != oldValue else { return }
            onPauseBetweenSidesChanged?()
        }
    }
    @Published public var selectedMedium: AlbumSideMedium = .vinylLP12

    public var onPauseBetweenSidesChanged: (() -> Void)?

    private let database: LibraryDatabase?
    private var currentTrackID: UUID?
    private var currentTrackElapsed: Double = 0
    private var savedPreSessionShuffleMode: ShuffleMode = .off

    public init(database: LibraryDatabase? = nil) {
        self.database = database
    }

    // MARK: - Derived Stage & Glance Metadata

    /// Active cassette side (`Side A` / `Side B`) derived from the current session side index.
    public var cassetteSideOverride: CassetteSide? {
        guard isSessionActive, let side = currentSide else { return nil }
        return side.index % 2 == 0 ? .a : .b
    }

    /// Active cassette tape length designation when running a cassette session.
    public var cassetteDesignationOverride: CassetteDesignation? {
        guard isSessionActive else { return nil }
        return activePlan?.cassetteDesignation
    }

    /// Formatted glance line for Now Playing, StandBy, and iPad split view (e.g., `"Side A · 3 of 6 · 14:02 left"`).
    public var formattedGlanceLine: String? {
        guard isSessionActive, let label = sessionSideLabel else { return nil }
        if let remaining = sideRemainingSeconds {
            return String(localized: "\(label) · \(HeardInFullIndexEntry.formatDuration(remaining)) left")
        }
        return label
    }

    // MARK: - Session Lifecycle

    /// Starts a new Album Session for `tracks`, locking shuffle/crossfade/skip-silence/repeat off
    /// and saving the exact prior playback state for restoration on exit.
    public func startSession(
        albumKey: String,
        albumTitle: String,
        albumArtist: String,
        tracks: [Track],
        medium: AlbumSideMedium? = nil,
        pauseBetweenSides: Bool? = nil,
        playback: MobilePlaybackController,
        now: Date = Date()
    ) async {
        let ordered = EditionMatcher.playOrder(tracks)
        guard !ordered.isEmpty else { return }

        if isSessionActive {
            _ = await endSession(playback: playback, at: now)
        }

        let resolvedMedium = medium ?? selectedMedium
        selectedMedium = resolvedMedium
        if let pauseBetweenSides {
            self.pauseBetweenSides = pauseBetweenSides
        }

        let plan = AlbumSessionPlanner.plan(tracks: ordered, medium: resolvedMedium)
        let previousState = playback.currentAlbumSessionPlaybackState()
        savedPreSessionShuffleMode = playback.shuffleMode
        let signalSummary = Self.formatSignalPathSummary(telemetry: playback.telemetry, track: ordered.first)

        let tracker = AlbumSessionTracker(
            albumKey: albumKey,
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            plan: plan,
            startedAt: now,
            previousPlaybackState: previousState,
            signalPathSummary: signalSummary
        )

        activeTracker = tracker
        activePlan = plan
        isSessionActive = true
        pendingSideBreakLabel = nil
        currentTrackID = ordered.first?.id
        currentTrackElapsed = 0

        playback.applyAlbumSessionPlaybackState(.sessionLocked)
        await playback.playForAlbumSession(
            tracks: ordered,
            sourceLabel: String(localized: "\(albumTitle) · Session")
        )

        if let first = ordered.first {
            handleTrackStarted(first, telemetry: playback.telemetry, at: now)
        }
        playback.refreshSystemOutputsForSessionChange()
    }

    /// Convenience starter accepting a `GroupedAlbum` and optional track override.
    public func startSession(
        album: GroupedAlbum,
        tracks: [Track]? = nil,
        medium: AlbumSideMedium? = nil,
        pauseBetweenSides: Bool? = nil,
        playback: MobilePlaybackController,
        now: Date = Date()
    ) async {
        let resolvedTracks = tracks ?? album.tracks
        let key = resolvedTracks.first.map { AlbumGrouper.canonicalAlbumKey(for: $0) } ?? album.id
        await startSession(
            albumKey: key,
            albumTitle: album.title,
            albumArtist: album.albumArtist,
            tracks: resolvedTracks,
            medium: medium,
            pauseBetweenSides: pauseBetweenSides,
            playback: playback,
            now: now
        )
    }

    /// Ends the active Album Session, restores the exact prior playback state, and persists
    /// the listening receipt into SQLite (`album_sessions`).
    @discardableResult
    public func endSession(
        playback: MobilePlaybackController,
        at date: Date = Date()
    ) async -> AlbumSessionRecord? {
        guard let record = finishSessionCore(playback: playback, at: date) else { return nil }
        if let database {
            try? await database.insertAlbumSession(record)
        }
        return record
    }

    /// Synchronous entry point for callers like `stopPlayback()` and `clearQueue()` that must
    /// immediately conclude session state and restore playback options while persisting asynchronously.
    @discardableResult
    public func endSessionSynchronouslyAndPersist(
        playback: MobilePlaybackController,
        at date: Date = Date()
    ) -> AlbumSessionRecord? {
        guard let record = finishSessionCore(playback: playback, at: date) else { return nil }
        if let database {
            Task {
                try? await database.insertAlbumSession(record)
            }
        }
        return record
    }

    private func finishSessionCore(
        playback: MobilePlaybackController,
        at date: Date
    ) -> AlbumSessionRecord? {
        guard var tracker = activeTracker else { return nil }
        let record = tracker.finish(at: date)
        let restored = tracker.restoredPlaybackState
        let restoredShuffleMode = savedPreSessionShuffleMode

        activeTracker = nil
        activePlan = nil
        isSessionActive = false
        currentSide = nil
        sessionSideLabel = nil
        sideRemainingSeconds = nil
        isAtSideTail = false
        pendingSideBreakLabel = nil
        currentTrackID = nil
        currentTrackElapsed = 0
        savedPreSessionShuffleMode = .off
        lastCompletedRecord = record

        playback.applyAlbumSessionPlaybackState(restored, shuffleModeOverride: restoredShuffleMode)
        playback.refreshSystemOutputsForSessionChange()
        return record
    }

    // MARK: - Playback Event Hooks

    public func handleTrackStarted(
        _ track: Track,
        telemetry: MobilePlaybackTelemetry? = nil,
        at date: Date = Date()
    ) {
        guard var tracker = activeTracker, tracker.isActive else { return }
        tracker.trackStarted(track.id, at: date)
        if let telemetry {
            tracker.signalPathSummary = Self.formatSignalPathSummary(telemetry: telemetry, track: track)
        }
        activeTracker = tracker
        currentTrackID = track.id
        currentTrackElapsed = 0
        pendingSideBreakLabel = nil
        recomputeSideMetrics(trackID: track.id, elapsedSeconds: 0)
    }

    public func handleProgress(
        trackID: UUID,
        positionSeconds: Double,
        durationSeconds: Double,
        at date: Date = Date()
    ) {
        guard var tracker = activeTracker, tracker.isActive else { return }
        tracker.progress(trackID, positionSeconds: positionSeconds, durationSeconds: durationSeconds, at: date)
        activeTracker = tracker
        currentTrackID = trackID
        currentTrackElapsed = max(0, positionSeconds)
        recomputeSideMetrics(trackID: trackID, elapsedSeconds: positionSeconds)
    }

    public func handleTrackSkipped(_ trackID: UUID, at date: Date = Date()) {
        guard var tracker = activeTracker, tracker.isActive else { return }
        tracker.skipped(trackID, at: date)
        activeTracker = tracker
    }

    public func handlePaused(at date: Date = Date()) {
        guard var tracker = activeTracker, tracker.isActive else { return }
        tracker.paused(at: date)
        activeTracker = tracker
    }

    public func handleResumed(at date: Date = Date()) {
        guard var tracker = activeTracker, tracker.isActive else { return }
        tracker.resumed(at: date)
        activeTracker = tracker
        pendingSideBreakLabel = nil
    }

    /// Returns the upcoming side label if `pauseBetweenSides` is enabled and advancing crosses a side boundary.
    public func upcomingSideBreakLabel(fromTrackID: UUID, toTrackID: UUID) -> String? {
        guard isSessionActive, pauseBetweenSides, let plan = activePlan else { return nil }
        guard let fromSide = plan.side(containingTrackID: fromTrackID),
              let toSide = plan.side(containingTrackID: toTrackID),
              toSide.index != fromSide.index else {
            return nil
        }
        return toSide.label
    }

    public func markPendingSideBreak(label: String) {
        pendingSideBreakLabel = label
    }

    public func resumeAfterSideBreak(playback: MobilePlaybackController) {
        pendingSideBreakLabel = nil
        playback.resumePlayback()
    }

    // MARK: - Private Helpers

    private func recomputeSideMetrics(trackID: UUID, elapsedSeconds: Double) {
        guard let plan = activePlan else {
            if currentSide != nil { currentSide = nil }
            if sessionSideLabel != nil { sessionSideLabel = nil }
            if sideRemainingSeconds != nil { sideRemainingSeconds = nil }
            if isAtSideTail { isAtSideTail = false }
            return
        }
        let side = plan.side(containingTrackID: trackID)
        if currentSide != side {
            currentSide = side
        }
        let nextLabel = plan.glanceLabel(forTrackID: trackID)
        if sessionSideLabel != nextLabel {
            sessionSideLabel = nextLabel
        }
        let remaining = plan.remainingSecondsOnSide(forTrackID: trackID, elapsedInTrack: elapsedSeconds)
        let shouldPublishRemaining: Bool
        switch (sideRemainingSeconds, remaining) {
        case (nil, nil):
            shouldPublishRemaining = false
        case (nil, .some), (.some, nil):
            shouldPublishRemaining = true
        case let (.some(prev), .some(next)):
            shouldPublishRemaining = Int(max(0.0, prev).rounded()) != Int(max(0.0, next).rounded())
        }
        if shouldPublishRemaining {
            sideRemainingSeconds = remaining
        }

        let nextTail: Bool
        if let side, let remaining, side.totalDurationSeconds > 0 {
            let tailWindow = min(15.0, max(4.0, side.totalDurationSeconds * 0.08))
            nextTail = remaining <= tailWindow
        } else {
            nextTail = false
        }
        if isAtSideTail != nextTail {
            isAtSideTail = nextTail
        }
    }

    public static func formatSignalPathSummary(
        telemetry: MobilePlaybackTelemetry,
        track: Track?
    ) -> String {
        var sourcePart = ""
        if let track {
            var bits: [String] = [track.format.displayName]
            if track.sampleRate > 0 {
                let khz = Double(track.sampleRate) / 1000.0
                let rateText = khz.truncatingRemainder(dividingBy: 1.0) < 0.05
                    ? "\(Int(clamped: khz.rounded()))"
                    : String(format: "%.1f", khz)
                bits.append(track.storedBitDepth.map { "\($0)/\(rateText)" } ?? "\(rateText) kHz")
            }
            sourcePart = bits.joined(separator: " ")
        } else if !telemetry.formattedBadge.isEmpty {
            sourcePart = telemetry.formattedBadge
        }

        let route = telemetry.outputRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let dspTag = telemetry.activeDSPStages.isEmpty ? String(localized: "Direct") : "DSP"
        if !sourcePart.isEmpty && !route.isEmpty {
            return "\(sourcePart) → \(route) · \(dspTag)"
        }
        if !sourcePart.isEmpty {
            return "\(sourcePart) · \(dspTag)"
        }
        return route.isEmpty ? String(localized: "Lossless Direct") : "\(route) · \(dspTag)"
    }
}
