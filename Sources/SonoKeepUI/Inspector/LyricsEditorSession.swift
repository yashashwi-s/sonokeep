import Foundation
import SonoKeepCore
import SonoKeepMetadata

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
    /// The text as the library has it, or nil when that is not known. Whatever differs from it is not saved yet.
    private var saved: LyricsData?

    /// True once the text belongs to the song on screen. Nothing may be edited or saved before that.
    var isReady: Bool {
        trackID != nil && textTrackID == trackID
    }

    var hasContent: Bool {
        Self.hasText(syncedLRC) || Self.hasText(plainText)
    }

    /// What is saved and shown. Text without a single time in the editor for timed lyrics counts as plain lyrics.
    var lyrics: LyricsData {
        LyricsManager.untimedAsPlain(LyricsData(
            plainText: Self.hasText(plainText) ? plainText : nil,
            syncedLRC: Self.hasText(syncedLRC) ? syncedLRC : nil
        ))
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
        markSaved()
        return true
    }

    mutating func markSaved() {
        saved = LyricsData(plainText: plainText, syncedLRC: syncedLRC)
    }

    /// The library changed, as after an undo or a sync: shows its lyrics now, unless there is text here that is not saved.
    @discardableResult
    mutating func applyChangeInLibrary(_ lyrics: LyricsData, for id: UUID) -> Bool {
        guard trackID == id, isReady, saved == LyricsData(plainText: plainText, syncedLRC: syncedLRC) else { return false }
        textTrackID = nil
        return applyLoaded(lyrics, for: id)
    }

    /// The Sync Studio saved the whole text, but gives back only the lines with a time. Without the others as plain lyrics here,
    /// the next save would take them out of the library.
    @discardableResult
    mutating func applyPlainText(savedByStudio lyrics: LyricsData, for id: UUID) -> Bool {
        guard trackID == id, isReady, !Self.hasText(plainText), let plain = lyrics.plainText, Self.hasText(plain) else { return false }
        plainText = plain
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
        saved = nil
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
