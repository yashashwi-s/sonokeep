import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 40. All tracks of a CUE album have the same file path, and the library allows that.
/// Whoever joins rows "because the new path is taken" must not join these. Green at b4ad6911, red with a repair that
/// compares the path alone.
final class FolderRenameKeepsCueTracksTests: XCTestCase {
    func testAllTracksOfACueAlbumStayAfterTheFolderIsRenamed() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
        try await db.upsertSource(source)
        let tracks = (1...3).map { number in
            Track(
                sourceID: source.id, filePath: "/Volumes/Music/Old/Album.flac",
                cueSheetPath: "/Volumes/Music/Old/Album.cue", cueTrackNumber: number,
                cueStartSeconds: Double(number - 1) * 60, title: "Part \(number)"
            )
        }
        try await db.upsertTracks(tracks)
        let moved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id, oldPrefix: "/Volumes/Music/Old", newPrefix: "/Volumes/Music/New"
        )
        XCTAssertEqual(moved, 3)
        let stored = try await db.fetchTracks(filePath: "/Volumes/Music/New/Album.flac")
        XCTAssertEqual(stored.map(\.id), tracks.map(\.id))
        XCTAssertEqual(stored.compactMap(\.cueTrackNumber), [1, 2, 3])
    }
}
