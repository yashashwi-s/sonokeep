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
        public var progress: Double
        public var elapsedSeconds: Double
        public var durationSeconds: Double
        public var accentRawValue: String

        public init(
            trackTitle: String,
            artistName: String,
            albumName: String,
            formatBadge: String,
            isPlaying: Bool,
            progress: Double,
            elapsedSeconds: Double,
            durationSeconds: Double,
            accentRawValue: String
        ) {
            self.trackTitle = trackTitle
            self.artistName = artistName
            self.albumName = albumName
            self.formatBadge = formatBadge
            self.isPlaying = isPlaying
            self.progress = min(1.0, max(0.0, progress))
            self.elapsedSeconds = max(0.0, elapsedSeconds)
            self.durationSeconds = max(0.0, durationSeconds)
            self.accentRawValue = accentRawValue
        }
    }

    public var sessionID: String

    public init(sessionID: String = "sonokeep-playback") {
        self.sessionID = sessionID
    }
}
#endif
