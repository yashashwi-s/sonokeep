import XCTest
@testable import SonoKeepCore

final class ManySongsInOneTransactionTests: XCTestCase {
    /// Songs from a sync are saved inside a transaction that also reads them. For every song SQLite looked through all
    /// that had been written before, and a full sync of a big library stood still for minutes.
    func testSongsFromASyncAreSavedAsQuicklyAsOthers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ManySongs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        var songs = (0..<8_000).map { index -> Track in
            var song = Track(filePath: "/music/\(index).flac", format: .flac, title: "Song \(index) with a usual title")
            song.album = "Album \(index / 12)"
            song.artists = ["Artist \(index / 60)"]
            return song
        }
        try await database.upsertTracks(songs)
        func seconds(_ work: () async throws -> Void) async rethrows -> Double {
            let start = Date()
            try await work()
            return Date().timeIntervalSince(start)
        }
        let before = songs
        // Each way twice, and the better time counts: a busy machine can hold up either.
        var alone = Double.infinity, fromSync = Double.infinity
        for ratings in [(40, 100), (60, 80)] {
            for index in songs.indices { songs[index].rating = ratings.0 }
            alone = min(alone, try await seconds { try await database.upsertTracks(songs) })
            for index in songs.indices { songs[index].rating = ratings.1 }
            fromSync = min(fromSync, try await seconds {
                try await database.upsertPulledTracks(songs, readAs: before, originDeviceID: "mac")
            })
        }
        print("Songs saved alone in \(alone) s, from a sync in \(fromSync) s")
        XCTAssertLessThan(fromSync, alone * 3 + 1)
        let saved = try await database.fetchAllTracks().filter { $0.rating == 80 }.count
        XCTAssertEqual(saved, songs.count)
        await database.close()
    }

    /// A song that cannot be saved takes back everything of the transaction around it.
    func testAFailureStillTakesEverythingBack() async throws {
        struct Stop: Error {}
        let database = try LibraryDatabase(inMemory: true)
        try await database.upsertTracks([Track(filePath: "/music/a.flac", format: .flac, title: "A")])
        do {
            try await database.failAfterSaving(Track(filePath: "/music/b.flac", format: .flac, title: "B"), with: Stop())
            XCTFail("It has to fail")
        } catch is Stop {}
        let titles = try await database.fetchAllTracks().map(\.title)
        XCTAssertEqual(titles, ["A"])
        await database.close()
    }
}

private extension LibraryDatabase {
    func failAfterSaving(_ song: Track, with error: some Error) throws {
        try withTransaction {
            try upsertTracks([song])
            throw error
        }
    }
}
