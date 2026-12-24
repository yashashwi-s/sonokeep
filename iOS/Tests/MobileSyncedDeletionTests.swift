import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What the next sync must not bring back, and what it must not miss.
final class MobileSyncedDeletionTests: XCTestCase {
    func testADeletedBookmarkIsNotedForTheMac() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let bookmark = TrackBookmark(trackID: UUID(), trackPath: "/Music/Harbour.flac", positionSeconds: 12, name: "Chorus")
        try await database.upsertBookmark(bookmark)
        try await database.deleteBookmarkForGood(bookmark)

        let left = try await database.fetchAllBookmarks()
        let notes = try await database.fetchSidecarTombstones()
        XCTAssertTrue(left.isEmpty)
        XCTAssertEqual(notes.map(\.entityKind), [SidecarMergeEngine.EntityKind.bookmark])
    }

    func testADeletedRecordIsNotedForTheMac() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let record = PhysicalEdition(artist: "Tess Arden", title: "Low Tide", format: .lp12)
        try await database.upsertPhysicalEdition(record)
        try await database.deletePhysicalEditionForGood(record)

        let left = try await database.fetchAllPhysicalEditions()
        let notes = try await database.fetchSidecarTombstones()
        XCTAssertTrue(left.isEmpty)
        XCTAssertEqual(notes.map(\.entityKind), [SidecarMergeEngine.EntityKind.physicalEdition])
    }

    func testAMacWithARestoredBackupIsAskedForEverything() {
        XCTAssertEqual(MobileSyncManager.firstChangeToAskFor(known: 900, latestOnMac: 640), 0)
        XCTAssertEqual(MobileSyncManager.firstChangeToAskFor(known: 900, latestOnMac: 900), 900)
        XCTAssertEqual(MobileSyncManager.firstChangeToAskFor(known: 900, latestOnMac: 1_200), 900)
        // A Mac that names no number says nothing about its library.
        XCTAssertEqual(MobileSyncManager.firstChangeToAskFor(known: 900, latestOnMac: 0), 900)
    }
}
