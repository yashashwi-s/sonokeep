import Foundation
import SonoKeepCore

/// The text in the lyrics editor and the song it belongs to.
///
/// Loading and looking up lyrics take time, and the song on screen can change meanwhile. Each result
/// names the song it was requested for and is refused if that song is no longer on screen, so one
/// song's lyrics can never be shown under, or saved to, another.
struct LyricsEditorSession: Equatable {
    /// The song on screen.
    private(set) var trackID: UUID?
    /// The song the text belongs to. Differs from `trackID` until that song's lyrics have loaded.
    private(set) var textTrackID: UUID?
    var syncedLRC: String = ""
    var plainText: String = ""

    /// True once the text belongs to the song on screen. Nothing may be edited or saved before that.
    var isReady: Bool {
        trackID != nil && textTrackID == trackID
    }

    var hasContent: Bool {
        Self.hasText(syncedLRC) || Self.hasText(plainText)
    }

    var lyrics: LyricsData {
        LyricsData(
            plainText: Self.hasText(plainText) ? plainText : nil,
            syncedLRC: Self.hasText(syncedLRC) ? syncedLRC : nil
        )
    }

    mutating func show(_ id: UUID) {
        trackID = id
    }

    /// Marks the text as stale so the next load replaces it.
    mutating func invalidateText() {
        textTrackID = nil
    }

    /// Fills the editor with a song's saved lyrics. Never replaces text already loaded or edited.
    @discardableResult
    mutating func applyLoaded(_ lyrics: LyricsData, for id: UUID) -> Bool {
        guard trackID == id, textTrackID != id else { return false }
        textTrackID = id
        syncedLRC = lyrics.syncedLRC ?? ""
        plainText = lyrics.plainText ?? ""
        return true
    }

    /// Applies an online result. Synced lyrics stay when the result only has plain text.
    @discardableResult
    mutating func applyLookup(_ lyrics: LyricsData, for id: UUID) -> Bool {
        guard trackID == id, isReady else { return false }
        if let synced = lyrics.syncedLRC, Self.hasText(synced) { syncedLRC = synced }
        if let plain = lyrics.plainText, Self.hasText(plain) { plainText = plain }
        return true
    }

    mutating func restore(_ draft: InspectorLyricsDraft) {
        trackID = draft.track.id
        textTrackID = draft.track.id
        syncedLRC = draft.syncedLRC
        plainText = draft.plainText
    }

    private static func hasText(_ text: String) -> Bool {
        text.contains { !$0.isWhitespace }
    }
}

/// Lyrics typed but not saved. Kept on `AppState` so the song changing, another Inspector tab or
/// closing the panel does not lose them.
struct InspectorLyricsDraft {
    let track: Track
    let syncedLRC: String
    let plainText: String
    let libraryGeneration: UInt64
}

/// The song and text the Sync Studio was opened with. The sheet keeps these while playback moves on.
struct LyricsSyncStudioTarget: Identifiable {
    let id = UUID()
    let track: Track
    let initialText: String
}
