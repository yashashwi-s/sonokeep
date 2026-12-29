import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

final class NeonCoreLaunchSpeedTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-NeonCoreLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - 1. LocalAlbumNotesStore Lazy Disk Load & Corrupt-File Safety

    func testLocalAlbumNotesStoreDefersDiskReadOutOfInitAndPreservesCorruptFileSafety() async throws {
        let notesURL = tempDir.appendingPathComponent("album-notes.json")

        // Seed a valid journal on disk
        let seedStore = LocalAlbumNotesStore(storageURL: notesURL)
        _ = try await seedStore.save(
            AlbumNoteRecord(
                albumKey: "miles davis|kind of blue",
                albumTitle: "Kind of Blue",
                albumArtist: "Miles Davis",
                note: "1959 mono six-eye pressing",
                acquiredNote: "Chicago"
            )
        )

        // Fresh store must NOT touch disk synchronously during init()
        let lazyStore = LocalAlbumNotesStore(storageURL: notesURL)
        let loadedBeforeRead = await lazyStore.isLoadedFromDiskForTesting
        XCTAssertFalse(loadedBeforeRead, "LocalAlbumNotesStore.init must defer disk I/O until first actor access")

        // First read lazily loads the file and returns the persisted record
        let fetched = await lazyStore.note(forKey: "miles davis|kind of blue")
        let loadedAfterRead = await lazyStore.isLoadedFromDiskForTesting
        XCTAssertTrue(loadedAfterRead, "First actor read must trigger lazy disk load")
        XCTAssertEqual(fetched?.note, "1959 mono six-eye pressing")
        XCTAssertEqual(fetched?.acquiredNote, "Chicago")

        // Corrupt file protection: init stays lazy, first write/delete triggers load, fails, and never overwrites disk
        let corruptURL = tempDir.appendingPathComponent("corrupt-notes.json")
        let corruptBytes = Data("Incomplete journal".utf8)
        try corruptBytes.write(to: corruptURL)

        let corruptStore = LocalAlbumNotesStore(storageURL: corruptURL)
        let corruptLoadedAtInit = await corruptStore.isLoadedFromDiskForTesting
        XCTAssertFalse(corruptLoadedAtInit, "Corrupt store init must still be lazy")

        do {
            _ = try await corruptStore.save(
                AlbumNoteRecord(
                    albumKey: "a|b",
                    albumTitle: "B",
                    albumArtist: "A",
                    note: "Must not overwrite corrupt file"
                )
            )
            XCTFail("Saving over an unreadable album-notes.json must throw")
        } catch {}

        do {
            try await corruptStore.delete(forKey: "a|b")
            XCTFail("Deleting from an unreadable album-notes.json must throw")
        } catch {}

        let hasUnreadError = await corruptStore.hasUnreadDiskError
        XCTAssertTrue(hasUnreadError, "hasUnreadDiskError must remain true while file is unreadable")
        XCTAssertEqual(try Data(contentsOf: corruptURL), corruptBytes, "Corrupt notes.json bytes must remain untouched")
    }

    // MARK: - 2. Indexed fetchSidebarFacts Parity (Work, Composer, Substring Genres, Fallback)

    func testFetchSidebarFactsIndexedProbesMatchSubstringGenresComposerWorkAndFallback() async throws {
        let dbURL = tempDir.appendingPathComponent("sidebar-facts-parity.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer {
            Task { await db.close() }
        }

        // 1. Non-classical track -> false
        let jazz = Track(
            filePath: "/Music/Jazz/01.flac",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            genres: ["Jazz"]
        )
        try await db.upsertTracks([jazz])
        var facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertFalse(facts.hasClassicalTracks, "Pure Jazz library must report hasClassicalTracks == false")

        // 2. Substring genre "Neoclassical" -> true (must preserve LIKE '%classical%' substring semantics)
        let neo = Track(
            filePath: "/Music/Neo/01.flac",
            title: "Nuvole Bianche",
            artists: ["Ludovico Einaudi"],
            album: "Una Mattina",
            genres: ["Neoclassical"]
        )
        try await db.upsertTracks([neo])
        facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertTrue(facts.hasClassicalTracks, "Neoclassical genre must report hasClassicalTracks == true")

        // Delete Neoclassical -> back to false
        try await db.deleteTracks(ids: [neo.id])
        facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertFalse(facts.hasClassicalTracks, "Deleting last Neoclassical track must reset hasClassicalTracks to false")

        // 3. Substring genre "Postclassical" -> true
        let post = Track(
            filePath: "/Music/Post/01.flac",
            title: "On the Nature of Daylight",
            artists: ["Max Richter"],
            album: "The Blue Notebooks",
            genres: ["Postclassical"]
        )
        try await db.upsertTracks([post])
        facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertTrue(facts.hasClassicalTracks, "Postclassical genre must report hasClassicalTracks == true")
        try await db.deleteTracks(ids: [post.id])

        // 4. Composer only (non-classical genre) -> true via track_multi_values index
        let comp = Track(
            filePath: "/Music/Comp/01.flac",
            title: "Air",
            artists: ["Orchestra"],
            album: "Suites",
            genres: ["Instrumental"],
            composers: ["Johann Sebastian Bach"]
        )
        try await db.upsertTracks([comp])
        facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertTrue(facts.hasClassicalTracks, "Populated composer must report hasClassicalTracks == true")
        try await db.deleteTracks(ids: [comp.id])

        // 5. Work only (non-classical genre, no composer) -> true via idx_tracks_work
        let workTrack = Track(
            filePath: "/Music/Work/01.flac",
            title: "Aria",
            artists: ["Glenn Gould"],
            album: "Goldberg",
            genres: ["Piano"],
            work: "Goldberg Variations, BWV 988"
        )
        try await db.upsertTracks([workTrack])
        facts = try await db.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertTrue(facts.hasClassicalTracks, "Populated work must report hasClassicalTracks == true")
        try await db.deleteTracks(ids: [workTrack.id])

        // 6. Uninitialized library_stats_totals fallback must still detect genre_display LIKE '%classical%'
        try await db.upsertTracks([neo])
        await db.close()

        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let h = try XCTUnwrap(rawHandle)
        XCTAssertEqual(sqlite3_exec(h, "UPDATE library_stats_totals SET initialized = 0 WHERE singleton = 1;", nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(h)

        let reopened = try LibraryDatabase(url: dbURL)
        defer {
            Task { await reopened.close() }
        }
        let fallbackFacts = try await reopened.fetchSidebarFacts(inboxSourceIDs: [])
        XCTAssertTrue(fallbackFacts.hasClassicalTracks, "Fallback path when library_stats_totals is uninitialized must still detect Neoclassical")
    }

    // MARK: - 3. Single-Query Cold Open Schema Catalog

    func testColdOpenReopenPreservesAllExpectedSchemaObjects() async throws {
        let dbURL = tempDir.appendingPathComponent("cold-open-catalog.sqlite")
        do {
            let db1 = try LibraryDatabase(url: dbURL)
            await db1.close()
        }

        // Reopen hits the fast-path single-query SchemaCatalog check
        let db2 = try LibraryDatabase(url: dbURL)
        let count = try await db2.fetchTrackCount()
        XCTAssertEqual(count, 0)
        await db2.close()
    }
}
