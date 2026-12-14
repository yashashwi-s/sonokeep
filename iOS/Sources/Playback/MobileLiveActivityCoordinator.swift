import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import SonoKeepCore

/// Manages SonoKeep's iOS Lock Screen Live Activity & Dynamic Island lifecycle with strict update throttling
/// so playback updates stay smooth without burning ActivityKit update budgets.
@MainActor
public final class MobileLiveActivityCoordinator {
    public static let shared = MobileLiveActivityCoordinator()

    private struct UpdateKey: Equatable {
        let trackTitle: String
        let artistName: String
        let isPlaying: Bool
        let progressBucket: Int
        let formatBadge: String
        let accentRawValue: String
    }

    private var lastKey: UpdateKey?

    public init() {}

    public func sync(
        track: Track?,
        isPlaying: Bool,
        elapsedSeconds: Double,
        durationSeconds: Double,
        formatBadge: String,
        accentRawValue: String
    ) {
        #if canImport(ActivityKit) && !os(macOS)
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        guard let track else {
            endAllActivities()
            return
        }

        let progress = durationSeconds > 0.5 ? min(1.0, max(0.0, elapsedSeconds / durationSeconds)) : 0.0
        let bucket = Int((progress * 20.0).rounded()) // 5% steps to preserve ActivityKit budget
        let title = track.displayTitle
        let artist = track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay

        let key = UpdateKey(
            trackTitle: title,
            artistName: artist,
            isPlaying: isPlaying,
            progressBucket: bucket,
            formatBadge: formatBadge,
            accentRawValue: accentRawValue
        )
        guard key != lastKey else { return }
        lastKey = key

        let state = SonoKeepPlaybackAttributes.ContentState(
            trackTitle: title,
            artistName: artist,
            albumName: track.album,
            formatBadge: formatBadge,
            isPlaying: isPlaying,
            progress: progress,
            elapsedSeconds: elapsedSeconds,
            durationSeconds: durationSeconds,
            accentRawValue: accentRawValue
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(isPlaying ? 45 : 300))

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
        _ = (track, isPlaying, elapsedSeconds, durationSeconds, formatBadge, accentRawValue)
        #endif
    }

    public func endAllActivities() {
        lastKey = nil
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
