import XCTest
@testable import SonoKeepCore

/// The album and the classical page build their lists again after every heart, rating and play. Nothing may move then.
final class AlbumAndWorkOrderTests: XCTestCase {
    private func song(_ path: String, _ artist: String, _ album: String, year: Int? = nil, track: Int? = nil, disc: Int? = nil) -> Track {
        var song = Track(filePath: "/Music/\(path).flac", durationSeconds: 200, title: path)
        song.artists = [artist]
        song.album = album
        song.year = year
        song.trackNumber = track
        song.discNumber = disc
        return song
    }

    private func movement(
        _ path: String, _ album: String, work: String, composer: String = "J.S. Bach", number: Int? = nil, track: Int? = nil, disc: Int? = nil
    ) -> Track {
        var movement = song(path, "Pianist", album, track: track, disc: disc)
        movement.composers = [composer]
        movement.work = work
        movement.movementNumber = number
        return movement
    }

    func testAlbumsWithoutAYearComeLastAsInALargeLibrary() async throws {
        let songs = [
            song("1", "ABBA", "Arrival", year: 1976), song("2", "ABBA", "Bootleg"), song("3", "ABBA", "Chess", year: 1970),
            song("4", "ABBA", "Demos"), song("5", "ABBA", "Early", year: 1965)
        ]
        let expected = ["Early", "Chess", "Arrival", "Bootleg", "Demos"]
        let db = try LibraryDatabase(inMemory: true)
        try await db.upsertTracks(songs)
        let large = try await db.fetchAlbumSummaries().map(\.album)
        XCTAssertEqual(large, expected)
        for start in songs.indices {
            let turned = Array(songs[start...] + songs[..<start])
            XCTAssertEqual(LibraryDatabase.buildAlbums(from: turned).map(\.album), expected, "from song \(start + 1)")
        }
    }

    /// The number of albums beside an artist or a genre is the number of covers shown for it.
    func testCountedAlbumsAreTheAlbumsShown() {
        var nameless = song("6", "Queen", "  ")
        nameless.year = 1980
        let songs = [
            song("1", "Queen", "Greatest Hits"), song("2", "ABBA", "Greatest Hits"), song("3", "Queen feat. Bowie", "greatest hits"),
            song("4", "Queen", "Jazz"), song("5", "Queen", ""), nameless
        ]
        XCTAssertEqual(LibraryDatabase.buildAlbums(from: songs).count, 3)
        XCTAssertEqual(LibraryDatabase.albumCount(in: songs), 3)
        XCTAssertEqual(LibraryDatabase.albumCount(in: []), 0)
    }

    /// Track 1 of the second disc came before track 2 of the first one.
    func testAWorkOnSeveralDiscsIsPlayedDiscByDisc() {
        let places: [(disc: Int, track: Int)] = [(1, 1), (1, 2), (1, 3), (2, 1), (2, 2), (3, 1)]
        let opera = places.map { disc, track in
            movement("\(disc)-\(track)", "Don Giovanni", work: "Don Giovanni", track: track, disc: disc)
        }
        func paths(_ songs: [Track]) -> [String] {
            let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.title) })
            return LibraryDatabase.buildClassicalWorks(from: songs).flatMap(\.trackIDs).compactMap { byID[$0] }
        }
        let expected = ["1-1", "1-2", "1-3", "2-1", "2-2", "3-1"]
        XCTAssertEqual(paths(opera), expected)
        XCTAssertEqual(paths(opera.reversed()), expected)

        // The numbers of the movements begin again on every disc.
        let numbered = opera.map { song in
            var song = song
            song.movementNumber = song.trackNumber
            return song
        }
        XCTAssertEqual(paths(numbered.reversed()), expected)

        // One movement lacks its number.
        var gap = opera
        for index in gap.indices where index != 1 { gap[index].movementNumber = index + 1 }
        XCTAssertEqual(paths(gap.reversed()), expected)

        // Movements numbered through the whole work decide, whatever the tracks say.
        let whole = [movement("b", "Bonus", work: "Suite", number: 2, track: 1, disc: 1), movement("a", "Bonus", work: "Suite", number: 1, track: 9, disc: 2)]
        XCTAssertEqual(paths(whole), ["a", "b"])
    }

    /// The finale of the Ninth is often cut into several tracks that all have the number 4. They were played by their names.
    func testAMovementCutIntoSeveralTracksIsPlayedInTheOrderOfTheTracks() {
        let names = ["Allegro", "Molto vivace", "Adagio", "Presto", "O Freunde", "Allegro assai"]
        var ninth = names.enumerated().map { index, name in
            movement(name, "Ninth", work: "Symphony No. 9", number: min(index + 1, 4), track: index + 5)
        }
        func played(_ songs: [Track]) -> [String] {
            let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.title) })
            return LibraryDatabase.buildClassicalWorks(from: songs).flatMap(\.trackIDs).compactMap { byID[$0] }
        }
        func onPhone(_ songs: [Track]) -> [String] {
            ClassicalRepertoireIndex.build(from: songs).flatMap(\.works).flatMap(\.recordings).flatMap(\.movements).map(\.title)
        }
        XCTAssertEqual(played(ninth.reversed()), names)
        XCTAssertEqual(onPhone(ninth.reversed()), names)
        // The work begins at track 5 and one movement lacks its number.
        ninth = Array(ninth.prefix(4))
        ninth[1].movementNumber = nil
        XCTAssertEqual(played(ninth.reversed()), Array(names.prefix(4)))
        XCTAssertEqual(onPhone(ninth.reversed()), Array(names.prefix(4)))
    }

    /// Two piano recordings of one work have no conductor to tell them apart, and changed places by chance.
    func testRecordingsOfOneWorkKeepTheirPlaces() {
        let songs = (1...12).map { movement("\($0)", "Album \($0)", work: "Goldberg Variations", track: 1) }
        let expected = (1...12).map { "Album \($0)" }
        for _ in 0..<20 {
            XCTAssertEqual(LibraryDatabase.buildClassicalWorks(from: songs.shuffled()).map(\.album), expected)
        }
    }
}
