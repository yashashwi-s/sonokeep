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

    /// Conservative JSON byte cap enforced before ActivityKit serialization (strictly under ActivityKit's 4,096-byte limit).
    public nonisolated static let maxEncodedJSONBytes: Int = 3_200

    private struct UpdateKey: Equatable {
        let trackID: UUID
        let trackTitle: String
        let artistName: String
        let albumName: String
        let isPlaying: Bool
        let isLoved: Bool
        let formatBadge: String
        let artworkFilePath: String?
        let hideTrackTitleOnLockScreen: Bool
        let playbackRateTenths: Int
        let accentRawValue: String
        let sessionSideLabel: String?
        let sleepTimerBadgeKey: String?
    }

    private var lastKey: UpdateKey?
    private var lastAnchorStartDate: Date?
    private var lastPausedElapsedBucket: Int?
    private var latestOperationID: UInt64 = 0
    private var activeOperationTask: Task<Void, Never>?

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
        sessionSideLabel: String? = nil,
        sideRemainingSeconds: Double? = nil,
        now: Date = Date()
    ) -> (state: SonoKeepPlaybackAttributes.ContentState, staleDate: Date) {
        let safeDuration = max(0.0, durationSeconds)
        let clampedElapsed = safeDuration > 0 ? min(safeDuration, max(0.0, elapsedSeconds)) : max(0.0, elapsedSeconds)
        let progress = safeDuration > 0.5 ? min(1.0, max(0.0, clampedElapsed / safeDuration)) : 0.0
        let effectiveRate = max(0.25, playbackRate)
        // Minimize what crosses the ActivityKit boundary, including paused updates.
        let hideMetadataOnLockScreen = hideTrackTitleOnLockScreen
        let title = hideMetadataOnLockScreen ? "SonoKeep" : track.displayTitle
        let artist = hideMetadataOnLockScreen ? "" : (track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)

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

        let resolvedSideRemaining: Double? = hideTrackTitleOnLockScreen
            ? nil
            : sideRemainingSeconds.flatMap { $0.isFinite ? max(0.0, $0) : nil }
        let sideEndDate: Date?
        if isPlaying, let remaining = resolvedSideRemaining, remaining > 0.5 {
            let scaledSideRemaining = max(0.5, remaining / effectiveRate)
            sideEndDate = now.addingTimeInterval(scaledSideRemaining)
        } else {
            sideEndDate = nil
        }

        let rawState = SonoKeepPlaybackAttributes.ContentState(
            trackTitle: title,
            artistName: artist,
            albumName: hideMetadataOnLockScreen ? "" : track.album,
            formatBadge: hideMetadataOnLockScreen ? "" : formatBadge,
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
            accentRawValue: accentRawValue,
            sessionSideLabel: hideTrackTitleOnLockScreen ? nil : sessionSideLabel,
            sideRemainingSeconds: resolvedSideRemaining,
            sideEndDate: sideEndDate
        )
        let boundedState = Self.boundedContentState(rawState)
        return (boundedState, staleDate)
    }

    /// Enforces a strict combined encoded-JSON byte budget (`<= 3,200` bytes by default, well below
    /// ActivityKit's 4,096-byte cap) by progressively truncating long Unicode strings on grapheme/character
    /// boundaries until `JSONEncoder().encode(state).count <= maxBytes`.
    @available(iOS 16.2, *)
    public nonisolated static func boundedContentState(
        _ state: SonoKeepPlaybackAttributes.ContentState,
        maxBytes: Int = maxEncodedJSONBytes
    ) -> SonoKeepPlaybackAttributes.ContentState {
        let limit = max(512, maxBytes)
        let encoder = JSONEncoder()
        func encodedCount(_ candidate: SonoKeepPlaybackAttributes.ContentState) -> Int {
            (try? encoder.encode(candidate))?.count ?? Int.max
        }

        var bounded = state

        // Pass 0: always defensively bound abnormally long `accentRawValue` before returning or shrinking user-visible metadata.
        if bounded.accentRawValue.utf8.count > 64 {
            bounded.accentRawValue = "system"
        }

        if encodedCount(bounded) <= limit {
            return bounded
        }

        // Pass 1: apply generous initial UTF-8 byte caps on secondary fields first so short fields stay intact.
        bounded.albumName = truncateToUTF8Bytes(bounded.albumName, maxUTF8Bytes: 512)
        if encodedCount(bounded) <= limit { return bounded }

        if let label = bounded.sessionSideLabel {
            bounded.sessionSideLabel = truncateToUTF8Bytes(label, maxUTF8Bytes: 256)
            if encodedCount(bounded) <= limit { return bounded }
        }

        bounded.artistName = truncateToUTF8Bytes(bounded.artistName, maxUTF8Bytes: 512)
        if encodedCount(bounded) <= limit { return bounded }

        bounded.trackTitle = truncateToUTF8Bytes(bounded.trackTitle, maxUTF8Bytes: 640)
        if encodedCount(bounded) <= limit { return bounded }

        // Pass 2: progressively halve character lengths (handles heavy JSON escaping or tighter caps).
        for _ in 0..<16 {
            guard encodedCount(bounded) > limit else { return bounded }
            var shrankAny = false

            if !bounded.albumName.isEmpty {
                bounded.albumName = shrinkCharactersByHalf(bounded.albumName)
                shrankAny = true
                if encodedCount(bounded) <= limit { return bounded }
            }
            if let label = bounded.sessionSideLabel, !label.isEmpty {
                let next = shrinkCharactersByHalf(label)
                bounded.sessionSideLabel = next.isEmpty ? nil : next
                shrankAny = true
                if encodedCount(bounded) <= limit { return bounded }
            }
            if bounded.artistName.count > 1 {
                bounded.artistName = shrinkCharactersByHalf(bounded.artistName)
                shrankAny = true
                if encodedCount(bounded) <= limit { return bounded }
            }
            if bounded.trackTitle.count > 1 {
                bounded.trackTitle = shrinkCharactersByHalf(bounded.trackTitle)
                shrankAny = true
                if encodedCount(bounded) <= limit { return bounded }
            }

            if !shrankAny {
                break
            }
        }

        // Pass 3: extreme fallback if formatBadge, artworkFilePath, or accentRawValue alone exceeded budget.
        if encodedCount(bounded) > limit, !bounded.formatBadge.isEmpty {
            bounded.formatBadge = truncateToUTF8Bytes(bounded.formatBadge, maxUTF8Bytes: 64)
            if encodedCount(bounded) <= limit { return bounded }
        }
        if encodedCount(bounded) > limit, bounded.artworkFilePath != nil {
            bounded.artworkFilePath = nil
            if encodedCount(bounded) <= limit { return bounded }
        }
        if encodedCount(bounded) > limit, bounded.accentRawValue != "system" {
            bounded.accentRawValue = "system"
            if encodedCount(bounded) <= limit { return bounded }
        }
        if encodedCount(bounded) > limit {
            bounded.albumName = ""
            bounded.sessionSideLabel = nil
            bounded.formatBadge = ""
            bounded.artworkFilePath = nil
            bounded.accentRawValue = "system"
            bounded.artistName = truncateToUTF8Bytes(bounded.artistName, maxUTF8Bytes: 64)
            bounded.trackTitle = truncateToUTF8Bytes(bounded.trackTitle, maxUTF8Bytes: 64)
        }
        if encodedCount(bounded) > limit {
            bounded.artistName = truncateToUTF8Bytes(bounded.artistName, maxUTF8Bytes: 16)
            bounded.trackTitle = truncateToUTF8Bytes(bounded.trackTitle, maxUTF8Bytes: 16)
        }
        return bounded
    }

    private nonisolated static func truncateToUTF8Bytes(_ string: String, maxUTF8Bytes: Int) -> String {
        guard maxUTF8Bytes > 0 else { return "" }
        guard string.utf8.count > maxUTF8Bytes else { return string }
        let ellipsis = "…"
        let ellipsisBytes = ellipsis.utf8.count // 3 UTF-8 bytes
        let budget = maxUTF8Bytes > ellipsisBytes ? (maxUTF8Bytes - ellipsisBytes) : maxUTF8Bytes

        var used = 0
        var endIndex = string.startIndex
        for idx in string.indices {
            let charBytes = string[idx].utf8.count
            if used + charBytes > budget {
                break
            }
            used += charBytes
            endIndex = string.index(after: idx)
        }
        let prefix = String(string[..<endIndex])
        return maxUTF8Bytes > ellipsisBytes ? prefix + ellipsis : prefix
    }

    private nonisolated static func shrinkCharactersByHalf(_ string: String) -> String {
        let count = string.count
        guard count > 1 else { return "" }
        let target = count / 2
        if target <= 1 {
            return String(string.prefix(1))
        }
        let keep = max(1, target - 1)
        return String(string.prefix(keep)) + "…"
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
        sessionSideLabel: String? = nil,
        sideRemainingSeconds: Double? = nil,
        sleepTimerBadgeKey: String? = nil,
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
            sessionSideLabel: sessionSideLabel,
            sideRemainingSeconds: sideRemainingSeconds,
            now: now
        )

        // Note: `sideRemainingSeconds` is intentionally excluded from `UpdateKey` so ActivityKit
        // updates only on track or side transitions (never per-second ticking).
        let key = UpdateKey(
            trackID: track.id,
            trackTitle: payload.state.trackTitle,
            artistName: payload.state.artistName,
            albumName: payload.state.albumName,
            isPlaying: isPlaying,
            isLoved: payload.state.isLoved,
            formatBadge: payload.state.formatBadge,
            artworkFilePath: payload.state.artworkFilePath,
            hideTrackTitleOnLockScreen: payload.state.hideTrackTitleOnLockScreen,
            playbackRateTenths: Int((payload.state.playbackRate * 10.0).rounded()),
            accentRawValue: payload.state.accentRawValue,
            sessionSideLabel: payload.state.sessionSideLabel,
            sleepTimerBadgeKey: sleepTimerBadgeKey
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
            let pausedBucket = Int(clamped: (payload.state.elapsedSeconds / 3.0).rounded())
            needsTimeResync = pausedBucket != lastPausedElapsedBucket
        }

        guard key != lastKey || needsTimeResync else { return }

        let content = ActivityContent(state: payload.state, staleDate: payload.staleDate)
        let pausedBucket: Int? = isPlaying ? nil : Int(clamped: (payload.state.elapsedSeconds / 3.0).rounded())
        // After 8 hours iOS ends a Live Activity. It stays in the list and on the Lock Screen, but ignores updates.
        let all = Activity<SonoKeepPlaybackAttributes>.activities
        let activities = all.filter { $0.activityState == .active || $0.activityState == .stale }
        let finished = all.filter { $0.activityState != .active && $0.activityState != .stale }

        if let existing = activities.first {
            let duplicates = Array(activities.dropFirst()) + finished
            lastKey = key
            lastAnchorStartDate = payload.state.trackStartDate
            lastPausedElapsedBucket = pausedBucket
            latestOperationID &+= 1
            let opID = latestOperationID
            let priorTask = activeOperationTask
            activeOperationTask = Task { @MainActor [weak self] in
                await priorTask?.value
                for duplicate in duplicates {
                    await duplicate.end(nil, dismissalPolicy: .immediate)
                }
                guard let self, self.latestOperationID == opID else { return }
                await existing.update(content)
            }
        } else if isPlaying {
            for old in finished { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            let attributes = SonoKeepPlaybackAttributes()
            if let _ = try? Activity<SonoKeepPlaybackAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            ) {
                lastKey = key
                lastAnchorStartDate = payload.state.trackStartDate
                lastPausedElapsedBucket = nil
            }
        }
        #else
        _ = (track, isPlaying, elapsedSeconds, durationSeconds, formatBadge, accentRawValue, artworkFilePath, playbackRate, isLoved, hideTrackTitleOnLockScreen, sessionSideLabel, sideRemainingSeconds, sleepTimerBadgeKey, now)
        #endif
    }

    /// An app that is swiped away can't update its Live Activity any more. Without this the card goes on showing
    /// "playing". Waits for the system, two seconds at most, because the app ends right after.
    nonisolated static func endAllBeforeTermination() {
        #if canImport(ActivityKit) && !os(macOS)
        guard #available(iOS 16.2, *) else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for activity in Activity<SonoKeepPlaybackAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
        #endif
    }

    public func endAllActivities() {
        lastKey = nil
        lastAnchorStartDate = nil
        lastPausedElapsedBucket = nil
        latestOperationID &+= 1
        #if canImport(ActivityKit) && !os(macOS)
        guard #available(iOS 16.2, *) else { return }
        let activities = Activity<SonoKeepPlaybackAttributes>.activities
        guard !activities.isEmpty else { return }
        let priorTask = activeOperationTask
        activeOperationTask = Task { @MainActor in
            await priorTask?.value
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}
