import Foundation
import XCTest
@testable import SonoKeepCore

/// Files the app makes for itself and tidies away later. Deleting one too many costs an Undo or somebody's notes.
final class FilesLeftBehindTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepLeftBehind-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func library(_ name: String) async throws -> (LibraryDatabase, [Track]) {
        let db = try LibraryDatabase(url: folder.appendingPathComponent("\(name).sqlite"))
        let songs = (1...6).map { Track(filePath: "/Music/\(name)/\($0).flac", format: .flac, title: "\(name) \($0)", rating: $0 * 10) }
        try await db.upsertTracks(songs)
        return (db, songs)
    }

    /// Removed songs wait for Undo in a file. A second library or a second running copy of the app must not take it away.
    func testUndoOfARemovalSurvivesASecondLibraryAndACrashedApp() async throws {
        let files = FileManager.default, temporary = files.temporaryDirectory
        func place(_ name: String) throws -> URL {
            let file = temporary.appendingPathComponent(name)
            try Data("songs".utf8).write(to: file)
            return file
        }
        // No system gives out numbers this high, so this one belongs to an app that is gone. The parent of the tests runs.
        let crashed = try place("sonokeep-removed-1999999999-\(UUID().uuidString).sqlite")
        let running = try place("sonokeep-removed-\(getppid())-\(UUID().uuidString).sqlite")
        let unknown = try place("sonokeep-removed-notes-\(UUID().uuidString).sqlite")
        defer { for file in [crashed, running, unknown] { try? files.removeItem(at: file) } }

        let (first, firstSongs) = try await library("first")
        let (second, secondSongs) = try await library("second")
        let removedFirst = try await first.removeTracksKeepingRecord(ids: firstSongs.prefix(4).map(\.id))
        let firstRecord = try XCTUnwrap(removedFirst)
        XCTAssertFalse(files.fileExists(atPath: crashed.path), "what a crash left behind takes space for ever")
        XCTAssertTrue(files.fileExists(atPath: running.path), "the Undo of an app that runs")
        XCTAssertTrue(files.fileExists(atPath: unknown.path), "not made by SonoKeep")

        // The second library tidies up too, while the first still needs its file.
        let removedSecond = try await second.removeTracksKeepingRecord(ids: secondSongs.suffix(2).map(\.id))
        let secondRecord = try XCTUnwrap(removedSecond)
        _ = try await first.restoreRemovedTracks(firstRecord)
        _ = try await second.restoreRemovedTracks(secondRecord)
        for (db, songs) in [(first, firstSongs), (second, secondSongs)] {
            let there = try await db.fetchAllTracks()
            XCTAssertEqual(Set(there.map(\.id)), Set(songs.map(\.id)))
            XCTAssertEqual(there.map(\.title).sorted(), songs.map(\.title).sorted())
            XCTAssertEqual(there.map(\.rating).sorted(), songs.map(\.rating).sorted())
            await db.close()
        }
    }

    /// The first start of a new version takes the album notes over from their old place, once and never over newer ones.
    func testAlbumNotesMoveToTheirNewPlaceWithoutLosingAny() async throws {
        let old = folder.appendingPathComponent("Old/album-notes.json"), new = folder.appendingPathComponent("New/Deep/album-notes.json")
        XCTAssertFalse(LocalAlbumNotesStore.migrateLegacyFileIfNeeded(from: old, to: new), "nothing to take over")
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.path), "an empty file would hide notes that come back later")

        let before = LocalAlbumNotesStore(storageURL: old)
        _ = try await before.save(AlbumNoteRecord(albumKey: "blue", albumTitle: "Blue", albumArtist: "Joni", note: "The first record I bought"))
        let bytes = try Data(contentsOf: old)
        XCTAssertTrue(LocalAlbumNotesStore.migrateLegacyFileIfNeeded(from: old, to: new))
        XCTAssertEqual(try Data(contentsOf: old), bytes, "the old file stays")
        let after = LocalAlbumNotesStore(storageURL: new)
        let taken = await after.note(forKey: "blue")
        XCTAssertEqual(taken?.note, "The first record I bought")

        // At the next start the notes of today must not be replaced by those of then.
        _ = try await after.save(AlbumNoteRecord(albumKey: "blue", albumTitle: "Blue", albumArtist: "Joni", note: "Signed in 1994"))
        XCTAssertFalse(LocalAlbumNotesStore.migrateLegacyFileIfNeeded(from: old, to: new))
        let reopened = LocalAlbumNotesStore(storageURL: new)
        let today = await reopened.note(forKey: "blue")
        XCTAssertEqual(today?.note, "Signed in 1994")

        // A damaged old file is no reason to begin with a damaged new one.
        let damaged = folder.appendingPathComponent("damaged.json"), place = folder.appendingPathComponent("fresh.json")
        try bytes.prefix(bytes.count / 2).write(to: damaged)
        XCTAssertFalse(LocalAlbumNotesStore.migrateLegacyFileIfNeeded(from: damaged, to: place))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.path))
    }

    /// The time listened is known when the song ends, long after the play was counted. It must reach that play and no other.
    func testTheTimeListenedReachesOnlyItsOwnPlay() async throws {
        let (db, songs) = try await library("plays")
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        for (song, minutes) in [(songs[0], 0.0), (songs[0], 10), (songs[1], 10)] {
            try await db.recordPlay(trackID: song.id, durationPlayed: 30, playedAt: now.addingTimeInterval(minutes * 60))
        }
        try await db.updateLatestPlayDuration(trackID: songs[0].id, playedAt: now.addingTimeInterval(600), durationPlayed: 245)
        // A second message about the same play knows less, as after a pause at the end.
        try await db.updateLatestPlayDuration(trackID: songs[0].id, playedAt: now.addingTimeInterval(600), durationPlayed: 40)
        let history = try await db.fetchPlayHistory(limit: 10)
        XCTAssertEqual(history.count, 3)
        for play in history {
            let isIt = play.trackID == songs[0].id && play.playedAt > now.addingTimeInterval(300)
            XCTAssertEqual(play.durationPlayedSeconds, isIt ? 245 : 30, "\(play.trackTitle) at \(play.playedAt)")
        }
        let events = try await db.fetchPlayEvents()
        XCTAssertEqual(events.map(\.durationSeconds).sorted(), [30, 30, 245])
        let played = try await db.fetchTrack(id: songs[0].id)
        XCTAssertEqual(played?.playCount, 2, "the time adds no play")
        await db.close()
    }
}
