import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import SonoKeepCore

/// Manages SonoKeep's iOS Lock Screen Live Activity & Dynamic Island lifecycle using native OS
/// `timerInterval` progress bounds so playback stays silky-smooth with minimal ActivityKit updates
/// and zero premature stale expiry.
@MainActor
public final class MobileLiveActivityCoordinator {
    public static let shared = MobileLiveActivityCoordinator()

    private struct UpdateKey: Equatable {
        let trackID: UUID
        let trackTitle: String
        let artistName: String
        let isPlaying: Bool
        let isLoved: Bool
        let formatBadge: String
        let artworkFilePath: String?
        let hideTrackTitleOnLockScreen: Bool
        let playbackRateTenths: Int
        let accentRawValue: String
    }

    private var lastKey: UpdateKey?
    private var lastAnchorStartDate: Date?
    private var lastPausedElapsedBucket: Int?

    public init() {}

    #if canImport(ActivityKit) && !os(macOS)
    /// Pure helper constructing a `ContentState` with OS `timerInterval` dates and an accurate `staleDate`
    /// (end-of-track + 60s when playing, 30 min when paused) so the Live Activity never goes stale mid-song.
    @available(iOS 16.2, *)
    public static func makeContentState(
        track: Track,
        isPlaying: Bool,
        elapsedSeconds: Double,
        durationSeconds: Double,
        formatBadge: String,
        accentRawValue: String,
        artworkFilePath: String? = nil,
        playbackRate: Double = 1.0,
        isLoved: Bool? = nil,
        hideTrackTitleOnLockScreen: Bool = false,
        now: Date = Date()
    ) -> (state: SonoKeepPlaybackAttributes.ContentState, staleDate: Date) {
        let safeDuration = max(0.0, durationSeconds)
        let clampedElapsed = safeDuration > 0 ? min(safeDuration, max(0.0, elapsedSeconds)) : max(0.0, elapsedSeconds)
        let progress = safeDuration > 0.5 ? min(1.0, max(0.0, clampedElapsed / safeDuration)) : 0.0
        let effectiveRate = max(0.25, playbackRate)
        let title = track.displayTitle
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay

        let startDate: Date?
        let endDate: Date?
        let staleDate: Date
        if isPlaying && safeDuration > 0.5 {
            let scaledElapsed = clampedElapsed / effectiveRate
            let scaledRemaining = max(0.5, (safeDuration - clampedElapsed) / effectiveRate)
            startDate = now.addingTimeInterval(-scaledElapsed)
            endDate = now.addingTimeInterval(scaledRemaining)
            staleDate = (endDate ?? now).addingTimeInterval(60)
        } else {
            startDate = nil
            endDate = nil
            staleDate = now.addingTimeInterval(1800)
        }

        let state = SonoKeepPlaybackAttributes.ContentState(
            trackTitle: title,
            artistName: artist,
            albumName: track.album,
            formatBadge: formatBadge,
            isPlaying: isPlaying,
            isLoved: isLoved ?? track.isLoved,
            progress: progress,
            elapsedSeconds: clampedElapsed,
            durationSeconds: safeDuration,
            playbackRate: effectiveRate,
            trackStartDate: startDate,
            trackEndDate: endDate,
            artworkFilePath: hideTrackTitleOnLockScreen ? nil : artworkFilePath,
            hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
            accentRawValue: accentRawValue
        )
        return (state, staleDate)
    }
    #endif

    public func sync(
        track: Track?,
        isPlaying: Bool,
        elapsedSeconds: Double,
        durationSeconds: Double,
        formatBadge: String,
        accentRawValue: String,
        artworkFilePath: String? = nil,
        playbackRate: Double = 1.0,
        isLoved: Bool? = nil,
        hideTrackTitleOnLockScreen: Bool = false,
        now: Date = Date()
    ) {
        #if canImport(ActivityKit) && !os(macOS)
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        guard let track else {
            endAllActivities()
            return
        }

        let payload = Self.makeContentState(
            track: track,
            isPlaying: isPlaying,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds,
            formatBadge: formatBadge,
            accentRawValue: accentRawValue,
            artworkFilePath: artworkFilePath,
            playbackRate: playbackRate,
            isLoved: isLoved,
            hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
            now: now
        )

        let key = UpdateKey(
            trackID: track.id,
            trackTitle: payload.state.trackTitle,
            artistName: payload.state.artistName,
            isPlaying: isPlaying,
            isLoved: payload.state.isLoved,
            formatBadge: formatBadge,
            artworkFilePath: payload.state.artworkFilePath,
            hideTrackTitleOnLockScreen: hideTrackTitleOnLockScreen,
            playbackRateTenths: Int((payload.state.playbackRate * 10.0).rounded()),
            accentRawValue: accentRawValue
        )

        // When playing, OS ProgressView(timerInterval:) advances automatically.
        // Only push a time-only update if the user sought or playback drifted by > 2.5 seconds.
        let needsTimeResync: Bool
        if isPlaying, let newStart = payload.state.trackStartDate {
            if let oldStart = lastAnchorStartDate {
                needsTimeResync = abs(newStart.timeIntervalSince(oldStart)) > 2.5
            } else {
                needsTimeResync = true
            }
        } else {
            let pausedBucket = Int((payload.state.elapsedSeconds / 3.0).rounded())
            needsTimeResync = pausedBucket != lastPausedElapsedBucket
        }

        guard key != lastKey || needsTimeResync else { return }
        lastKey = key
        lastAnchorStartDate = payload.state.trackStartDate
        lastPausedElapsedBucket = isPlaying ? nil : Int((payload.state.elapsedSeconds / 3.0).rounded())

        let content = ActivityContent(state: payload.state, staleDate: payload.staleDate)

        if let existing = Activity<SonoKeepPlaybackAttributes>.activities.first {
            Task {
                await existing.update(content)
            }
        } else if isPlaying {
            let attributes = SonoKeepPlaybackAttributes()
            _ = try? Activity<SonoKeepPlaybackAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        }
        #else
        _ = (track, isPlaying, elapsedSeconds, durationSeconds, formatBadge, accentRawValue, artworkFilePath, playbackRate, isLoved, hideTrackTitleOnLockScreen, now)
        #endif
    }

    public func endAllActivities() {
        lastKey = nil
        lastAnchorStartDate = nil
        lastPausedElapsedBucket = nil
        #if canImport(ActivityKit) && !os(macOS)
        guard #available(iOS 16.2, *) else { return }
        for activity in Activity<SonoKeepPlaybackAttributes>.activities {
            Task {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}
