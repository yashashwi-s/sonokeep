import Foundation
import XCTest
@testable import SonoKeepCore

/// A folder whose name is stored in both accent forms: an old row that is offline and the one in use.
final class FolderRenameTwinRowsTests: XCTestCase {
    func testRenamingAFolderWorksWhenAnOldRowHasTheOtherAccentForm() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
        try await db.upsertSource(source)
        let old = Track(sourceID: source.id, filePath: "/Volumes/Music/Cafe\u{0301}/01.flac", isOffline: true, title: "Song")
        let inUse = Track(sourceID: source.id, filePath: "/Volumes/Music/Caf\u{00E9}/01.flac", title: "Song")
        try await db.upsertTracks([old, inUse])

        let moved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id, oldPrefix: "/Volumes/Music/Caf\u{00E9}", newPrefix: "/Volumes/Music/Coffee"
        )
        XCTAssertGreaterThanOrEqual(moved, 1)
        let stored = try await db.fetchTrack(id: inUse.id)
        XCTAssertEqual(stored?.filePath, "/Volumes/Music/Coffee/01.flac")
    }
}
