import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. One source whose songs are stored with two spellings of the drive's name, both starting with the
/// same separated first letter. Renaming, removing a folder has to reach both.
final class MixedSpellingRootRenameTests: XCTestCase {
    private func library(_ roots: [String]) async throws -> (LibraryDatabase, LibrarySource, [Track]) {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Volumes/음악".precomposedStringWithCanonicalMapping)
        try await db.upsertSource(source)
        let songs = roots.enumerated().map { Track(sourceID: source.id, filePath: "\($1)/Album/0\($0).flac", title: "S\($0)") }
        try await db.upsertTracks(songs)
        return (db, source, songs)
    }
    private var roots: [String] {
        let nfd = "음악".decomposedStringWithCanonicalMapping
        let mixed = "음".decomposedStringWithCanonicalMapping + "악".precomposedStringWithCanonicalMapping
        return ["/Volumes/" + nfd, "/Volumes/" + mixed]
    }

    func testOneMixedSpellingAlone() async throws {
        let (db, source, _) = try await library([roots[1]])
        let n = try await db.updateTrackPathsForDirectoryRename(sourceID: source.id, oldPrefix: source.rootPath + "/Album", newPrefix: source.rootPath + "/New")
        XCTAssertEqual(n, 1)
    }
    func testRenameReachesBothSpellings() async throws {
        let (db, source, _) = try await library(roots)
        let n = try await db.updateTrackPathsForDirectoryRename(sourceID: source.id, oldPrefix: source.rootPath + "/Album", newPrefix: source.rootPath + "/New")
        XCTAssertEqual(n, 2)
    }
    func testRemovedFolderReachesBothSpellings() async throws {
        let (db, source, _) = try await library(roots)
        let n = try await db.markDirectoryOffline(sourceID: source.id, dirPrefix: source.rootPath + "/Album")
        XCTAssertEqual(n, 2)
    }
}
