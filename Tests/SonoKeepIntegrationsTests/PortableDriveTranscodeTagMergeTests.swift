import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

final class PortableDriveTranscodeTagMergeTests: XCTestCase {
    func testLibraryOnlyLoudnessAndPeakWinOverStaleFileValues() {
        var library = Track(filePath: "/music/song.flac", title: "Song")
        library.replayGainTrackDb = -3.0
        library.replayGainTrackPeak = 0.87
        library.replayGainAlbumDb = -2.5
        library.replayGainAlbumPeak = 0.91

        var onDisk = library
        onDisk.replayGainTrackDb = -11.0
        onDisk.replayGainTrackPeak = 0.99
        onDisk.replayGainAlbumDb = -10.0
        onDisk.replayGainAlbumPeak = 0.98

        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: library, file: onDisk)
        XCTAssertEqual(merged.replayGainTrackDb, -3.0)
        XCTAssertEqual(merged.replayGainTrackPeak, 0.87)
        XCTAssertEqual(merged.replayGainAlbumDb, -2.5)
        XCTAssertEqual(merged.replayGainAlbumPeak, 0.91)
    }

    func testLoudnessAndPeakFallBackToFileWhenLibraryHasNone() {
        let library = Track(filePath: "/music/song.flac", title: "Song")
        var onDisk = library
        onDisk.replayGainTrackDb = -7.25
        onDisk.replayGainTrackPeak = 0.94
        onDisk.replayGainAlbumDb = -6.5
        onDisk.replayGainAlbumPeak = 0.96

        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: library, file: onDisk)
        XCTAssertEqual(merged.replayGainTrackDb, -7.25)
        XCTAssertEqual(merged.replayGainTrackPeak, 0.94)
        XCTAssertEqual(merged.replayGainAlbumDb, -6.5)
        XCTAssertEqual(merged.replayGainAlbumPeak, 0.96)
    }

    func testVersionOneLegacyMetadataGuardPreservesLibraryRowAsIs() {
        var library = Track(
            filePath: "/music/song.flac",
            title: "My Title",
            artists: ["Mine"],
            album: "My Album",
            genres: ["Jazz"],
            year: 1999
        )
        library.lyricsPlain = "My saved lyrics"
        library.replayGainTrackDb = -4.0
        library.hasLegacyMetadataGuard = true

        var onDisk = Track(
            filePath: "/music/song.flac",
            title: "File Title",
            artists: ["File Artist"],
            album: "File Album",
            genres: ["Rock"],
            year: 2024
        )
        onDisk.lyricsPlain = "Old file lyrics"
        onDisk.replayGainTrackDb = -12.0

        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: library, file: onDisk)
        XCTAssertEqual(merged.title, "My Title")
        XCTAssertEqual(merged.artists, ["Mine"])
        XCTAssertEqual(merged.album, "My Album")
        XCTAssertEqual(merged.genres, ["Jazz"])
        XCTAssertEqual(merged.year, 1999)
        XCTAssertEqual(merged.lyricsPlain, "My saved lyrics")
        XCTAssertEqual(merged.replayGainTrackDb, -4.0)
    }

    func testLibraryOnlyLyricsWinOverStaleFileLyricsWhileOmittedOrEmptyFallsBackToFile() {
        // Library has plain & synced lyrics without userEditedFields: must not be overwritten by old file lyrics.
        var library = Track(filePath: "/music/song.flac", title: "Song")
        library.lyricsPlain = "Library plain lyrics"
        library.lyricsSyncedLRC = "[00:01.00]Library synced"

        var onDisk = library
        onDisk.lyricsPlain = "Old file plain"
        onDisk.lyricsSyncedLRC = "[00:01.00]Old file synced"

        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: library, file: onDisk)
        XCTAssertEqual(merged.lyricsPlain, "Library plain lyrics")
        XCTAssertEqual(merged.lyricsSyncedLRC, "[00:01.00]Library synced")
        XCTAssertEqual(merged.hasLyricsFlag, true)

        // Slim library row (bulk query omitted lyrics blobs): picks up current lyrics from the file on disk.
        var slimLibrary = Track(filePath: "/music/song.flac", title: "Song")
        slimLibrary.hasLyricsFlag = true
        let slimMerged = PortableFolderSyncEngine.mergeTranscodeTags(library: slimLibrary, file: onDisk)
        XCTAssertEqual(slimMerged.lyricsPlain, "Old file plain")
        XCTAssertEqual(slimMerged.lyricsSyncedLRC, "[00:01.00]Old file synced")

        // Explicitly cleared lyrics in Library Only mode stay cleared.
        var clearedLibrary = Track(filePath: "/music/song.flac", title: "Song")
        clearedLibrary.lyricsPlain = nil
        clearedLibrary.lyricsSyncedLRC = nil
        clearedLibrary.hasLyricsFlag = false
        clearedLibrary.userEditedFields = [TrackMetadataField.lyrics.rawValue]
        let clearedMerged = PortableFolderSyncEngine.mergeTranscodeTags(library: clearedLibrary, file: onDisk)
        XCTAssertNil(clearedMerged.lyricsPlain)
        XCTAssertNil(clearedMerged.lyricsSyncedLRC)
        XCTAssertEqual(clearedMerged.hasLyricsFlag, false)
    }

    func testUnmarkedFileTagEditsStillReachTranscodeWhileRespectingUserEditedFields() {
        var library = Track(
            filePath: "/music/song.flac",
            title: "Song",
            artists: ["Artist"],
            album: "Album",
            genres: ["Rock"],
            year: 2020
        )
        library.comment = "Library note"
        library.userEditedFields = [TrackMetadataField.comment.rawValue]

        var onDisk = library
        onDisk.genres = ["Jazz"]
        onDisk.year = 2025
        onDisk.comment = "File note"

        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: library, file: onDisk)
        XCTAssertEqual(merged.genres, ["Jazz"], "File tag edited during sync must still win when unmarked")
        XCTAssertEqual(merged.year, 2025)
        XCTAssertEqual(merged.comment, "Library note", "Library-only userEditedFields must stay protected")
    }
}
