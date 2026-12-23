import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Shared ActivityKit attributes for SonoKeep's Lock Screen Live Activity and Dynamic Island playback widget.
/// Compiled into both `SonoKeepMobile` and `SonoKeepWidgets` so Activity updates match identically across processes.
@available(iOS 16.2, *)
public struct SonoKeepPlaybackAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var trackTitle: String
        public var artistName: String
        public var albumName: String
        public var formatBadge: String
        public var isPlaying: Bool
        public var isLoved: Bool
        public var progress: Double
        public var elapsedSeconds: Double
        public var durationSeconds: Double
        public var playbackRate: Double
        public var trackStartDate: Date?
        public var trackEndDate: Date?
        public var artworkFilePath: String?
        public var hideTrackTitleOnLockScreen: Bool
        public var accentRawValue: String
        public var sessionSideLabel: String?
        public var sideRemainingSeconds: Double?
        public var sideEndDate: Date?

        public init(
            trackTitle: String,
            artistName: String,
            albumName: String,
            formatBadge: String,
            isPlaying: Bool,
            isLoved: Bool = false,
            progress: Double,
            elapsedSeconds: Double,
            durationSeconds: Double,
            playbackRate: Double = 1.0,
            trackStartDate: Date? = nil,
            trackEndDate: Date? = nil,
            artworkFilePath: String? = nil,
            hideTrackTitleOnLockScreen: Bool = false,
            accentRawValue: String,
            sessionSideLabel: String? = nil,
            sideRemainingSeconds: Double? = nil,
            sideEndDate: Date? = nil
        ) {
            self.trackTitle = trackTitle
            self.artistName = artistName
            self.albumName = albumName
            self.formatBadge = formatBadge
            self.isPlaying = isPlaying
            self.isLoved = isLoved
            self.progress = min(1.0, max(0.0, progress))
            self.elapsedSeconds = max(0.0, elapsedSeconds)
            self.durationSeconds = max(0.0, durationSeconds)
            self.playbackRate = max(0.25, playbackRate)
            self.trackStartDate = trackStartDate
            self.trackEndDate = trackEndDate
            self.artworkFilePath = artworkFilePath
            self.hideTrackTitleOnLockScreen = hideTrackTitleOnLockScreen
            self.accentRawValue = accentRawValue
            self.sessionSideLabel = sessionSideLabel
            self.sideRemainingSeconds = sideRemainingSeconds.flatMap { $0.isFinite ? max(0.0, $0) : nil }
            self.sideEndDate = sideEndDate
        }

        private enum CodingKeys: String, CodingKey {
            case trackTitle, artistName, albumName, formatBadge, isPlaying, isLoved
            case progress, elapsedSeconds, durationSeconds, playbackRate
            case trackStartDate, trackEndDate, artworkFilePath, hideTrackTitleOnLockScreen, accentRawValue
            case sessionSideLabel, sideRemainingSeconds, sideEndDate
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.trackTitle = try c.decode(String.self, forKey: .trackTitle)
            self.artistName = try c.decode(String.self, forKey: .artistName)
            self.albumName = try c.decodeIfPresent(String.self, forKey: .albumName) ?? ""
            self.formatBadge = try c.decodeIfPresent(String.self, forKey: .formatBadge) ?? ""
            self.isPlaying = try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
            self.isLoved = try c.decodeIfPresent(Bool.self, forKey: .isLoved) ?? false
            self.progress = min(1.0, max(0.0, try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0))
            self.elapsedSeconds = max(0.0, try c.decodeIfPresent(Double.self, forKey: .elapsedSeconds) ?? 0)
            self.durationSeconds = max(0.0, try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0)
            self.playbackRate = max(0.25, try c.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1.0)
            self.trackStartDate = try c.decodeIfPresent(Date.self, forKey: .trackStartDate)
            self.trackEndDate = try c.decodeIfPresent(Date.self, forKey: .trackEndDate)
            self.artworkFilePath = try c.decodeIfPresent(String.self, forKey: .artworkFilePath)
            self.hideTrackTitleOnLockScreen = try c.decodeIfPresent(Bool.self, forKey: .hideTrackTitleOnLockScreen) ?? false
            self.accentRawValue = try c.decodeIfPresent(String.self, forKey: .accentRawValue) ?? "system"
            self.sessionSideLabel = try c.decodeIfPresent(String.self, forKey: .sessionSideLabel)
            let rawRemaining = try c.decodeIfPresent(Double.self, forKey: .sideRemainingSeconds)
            self.sideRemainingSeconds = rawRemaining.flatMap { $0.isFinite ? max(0.0, $0) : nil }
            self.sideEndDate = try c.decodeIfPresent(Date.self, forKey: .sideEndDate)
        }

        /// Live OS progress interval used by `ProgressView(timerInterval:countsDown:)` when playing so
        /// Lock Screen and Dynamic Island scrub smoothly without waking SonoKeep or freezing.
        public var liveTimerInterval: ClosedRange<Date>? {
            guard isPlaying,
                  let start = trackStartDate,
                  let end = trackEndDate,
                  end > start else {
                return nil
            }
            return start...end
        }

        /// Privacy-aware title for Lock Screen and Dynamic Island surfaces.
        public var displayTitle: String {
            hideTrackTitleOnLockScreen ? "SonoKeep" : trackTitle
        }

        /// Privacy-aware subtitle for Lock Screen and Dynamic Island surfaces.
        public var displaySubtitle: String {
            if hideTrackTitleOnLockScreen {
                return isPlaying ? String(localized: "Private Listening") : String(localized: "Paused")
            }
            return albumName.isEmpty ? artistName : "\(artistName) · \(albumName)"
        }

        /// Privacy-aware artist line for compact Dynamic Island views.
        public var displayArtist: String {
            hideTrackTitleOnLockScreen ? (isPlaying ? String(localized: "Playing") : String(localized: "Paused")) : artistName
        }

        /// Old activity payloads may still carry a format while private.
        public var displayFormatBadge: String? {
            guard !hideTrackTitleOnLockScreen, !formatBadge.isEmpty else { return nil }
            return formatBadge
        }

        /// Privacy-aware Album Session side label without time suffix (e.g., `"Side A · 3 of 6"`), or `nil` outside sessions.
        public var displaySessionSideLabel: String? {
            guard !hideTrackTitleOnLockScreen,
                  let label = sessionSideLabel,
                  !label.isEmpty else {
                return nil
            }
            return label
        }

        /// Privacy-aware Album Session side line (e.g., `"Side A · 3 of 6 · 14:02 left"`), or `nil` outside sessions.
        public var formattedSessionLine: String? {
            guard !hideTrackTitleOnLockScreen,
                  let label = sessionSideLabel,
                  !label.isEmpty else {
                return nil
            }
            if let remaining = sideRemainingSeconds, remaining.isFinite {
                let total = Int(max(0, remaining).rounded())
                let h = total / 3600
                let m = (total % 3600) / 60
                let s = total % 60
                let timeText = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
                return String(localized: "\(label) · \(timeText) left")
            }
            return label
        }
    }

    public var sessionID: String

    public init(sessionID: String = "sonokeep-playback") {
        self.sessionID = sessionID
    }
}
#endif
