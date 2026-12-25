import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. Some letters have only one normalized form, and it is another letter: the 神 of many
/// Japanese names (U+FA19) turns into U+795E, the ohm sign (U+2126) into omega. A Mac keeps the letter as it was typed, and so
/// does the library. Looking only for the two normalized spellings finds none of these songs.
final class FolderWithCompatibilityLetterRenameTests: XCTestCase {
    private let names = ["\u{FA19}\u{8056}", "\u{F9DC}", "\u{2126}", "\u{212B}ngstrom"]

    func testRenamingTheFolderMovesItsSongs() async throws {
        for name in names {
            let db = try LibraryDatabase.inMemory()
            let source = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db.upsertSource(source)
            let song = Track(sourceID: source.id, filePath: "/Volumes/Music/\(name)/01.flac", title: "Song")
            try await db.upsertTracks([song])
            let moved = try await db.updateTrackPathsForDirectoryRename(
                sourceID: source.id, oldPrefix: "/Volumes/Music/\(name)", newPrefix: "/Volumes/Music/Renamed"
            )
            XCTAssertEqual(moved, 1, name)
            let stored = try await db.fetchTrack(id: song.id)
            XCTAssertEqual(stored?.filePath, "/Volumes/Music/Renamed/01.flac", name)
        }
    }

    /// "Reconnect" a music folder: the source gets its new place, so the songs have to come along.
    func testReconnectingTheMusicFolderMovesItsSongs() async throws {
        for name in names {
            let db = try LibraryDatabase.inMemory()
            var source = LibrarySource(name: "Music", rootPath: "/Volumes/\(name)")
            try await db.upsertSource(source)
            let song = Track(sourceID: source.id, filePath: "/Volumes/\(name)/Album/01.flac", title: "Song")
            try await db.upsertTracks([song])
            let old = source.rootPath
            source.rootPath = "/Volumes/New"
            let moved = try await db.relocateSource(source, from: old)
            XCTAssertEqual(moved, 1, name)
            let stored = try await db.fetchTrack(id: song.id)
            XCTAssertEqual(stored?.filePath, "/Volumes/New/Album/01.flac", name)
        }
    }

    func testRemovingTheFolderMarksItsSongsAsMissing() async throws {
        for name in names {
            let db = try LibraryDatabase.inMemory()
            let source = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db.upsertSource(source)
            try await db.upsertTracks([
                Track(sourceID: source.id, filePath: "/Volumes/Music/\(name)/01.flac", title: "Song")
            ])
            let marked = try await db.markDirectoryOffline(sourceID: source.id, dirPrefix: "/Volumes/Music/\(name)")
            XCTAssertEqual(marked, 1, name)
        }
    }
}
