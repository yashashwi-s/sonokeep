import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 79, a guard: what the database says about the album of a song is the same as what the song says.
final class QueueAlbumFactsMatchTheSongsTests: XCTestCase {
    func testDatabaseAndSongGiveTheSameAlbum() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-albums-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try LibraryDatabase(url: folder.appendingPathComponent("a.sqlite"))
        var songs: [Track] = []
        for (n, names) in [
            ("Blue", ["Miles Davis"], ["Miles Davis"]), (" blue ", ["miles davis"], ["MILES DAVIS "]), ("Blue", ["Joni Mitchell"], []),
            ("", ["A"], ["A"]), ("  ", ["B"], []), ("Duets", ["A", "B"], ["A", "B"]), ("Duets", ["C"], []), ("Été", ["É"], ["É"])
        ].enumerated() {
            for number in [2, 1] {
                songs.append(Track(filePath: "/m/\(n)-\(number).flac", format: .flac, title: "t", artists: names.1, album: names.0,
                                   albumArtists: names.2, trackNumber: number, discNumber: n == 0 ? nil : 1, isCompilation: n == 6))
            }
        }
        try await db.upsertTracks(songs)
        for many in [false, true] {
            // Above 2,000 songs all rows are read once.
            let ids = songs.map(\.id) + (many ? (0..<2_100).map { _ in UUID() } : [])
            let facts = try await db.fetchQueueAlbumMeta(ids: ids)
            XCTAssertEqual(facts.count, songs.count)
            for song in try await db.fetchAllTracks() {
                XCTAssertEqual(facts[song.id], PlayQueueManager.TrackAlbumMeta.make(
                    id: song.id, album: song.album, albumArtistDisplay: song.albumArtistDisplay,
                    discNumber: song.discNumber, trackNumber: song.trackNumber), "\(song.album) \(song.albumArtists)")
            }
        }
    }
}
