import XCTest
@testable import SonoKeepCore

/// Siri, Shortcuts and CarPlay ask for one album. They must get the one that the whole library would give.
final class PlayableAlbumLookupTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let albums = [
        "", " ", "Unknown Album", "Greatest Hits", "GREATEST HITS", "greatest  hits", "Greatest Hits (Disc 2)",
        "Greatest Hits [CD 1]", "CD 1", "Straße", "STRASSE", "Strasse", "STRAẞE", "Élan", "élan", "E\u{301}lan", "Elan",
        "Über", "u\u{308}ber", "ÜBER (CD 2)", "A|B", "B", "|", "Björk|Live", "Live", "ライブ", "İstanbul", "istanbul", "100%", "a_b"
    ]
    private static let artists = [
        "", " ", "Björk", "BJÖRK", "Bjo\u{308}rk", "Bjork", "Die Ärzte", "die ärzte", "Weiß", "WEISS", "Weiss",
        "Various Artists", "various", "V.A.", "Unknown Artist", "A|B", "A", "Bill Evans", "Bill Evans feat. Scott LaFaro",
        "Bill Evans (ft. Paul)", "Sigur Rós", "Sigur Ro\u{301}s", "久石譲"
    ]

    private func library(_ dice: inout Dice, songs: Int) -> [Track] {
        (0..<songs).map { number in
            func some(_ range: ClosedRange<Int>) -> [String] {
                (0..<Int.random(in: range, using: &dice)).map { _ in Self.artists.randomElement(using: &dice)! }
            }
            var track = Track(
                filePath: "/Music/\(Int.random(in: 0..<8, using: &dice))/\(number).flac",
                title: "Song \(Int.random(in: 0..<20, using: &dice))",
                artists: some(0...2),
                album: Self.albums.randomElement(using: &dice)!
            )
            track.albumArtists = Bool.random(using: &dice) ? [] : some(1...2)
            track.isCompilation = Int.random(in: 0..<8, using: &dice) == 0
            track.isOffline = Int.random(in: 0..<10, using: &dice) == 0
            track.trackNumber = Bool.random(using: &dice) ? Int.random(in: 1...9, using: &dice) : nil
            track.discNumber = Bool.random(using: &dice) ? Int.random(in: 1...2, using: &dice) : nil
            return track
        }
    }

    func testOneAlbumIsTheOneOfTheWholeLibrary() async throws {
        for seed in UInt64(1)...12 {
            var dice = Dice(state: seed)
            let database = try LibraryDatabase(inMemory: true)
            try await database.upsertTracks(library(&dice, songs: 250))
            let all = try await database.fetchGroupedAlbums(includeOffline: false)
            let keys = Set(all.map(\.id)).union(Self.albums).union(Self.albums.map { "björk|\($0)" }).union(["nobody|nothing"])
            for key in keys.sorted() {
                let title = AlbumGrouper.normalizeGroupingToken(key)
                let expected = all.first { $0.id == key } ?? all.first { AlbumGrouper.normalizeGroupingToken($0.title) == title }
                let found = try await database.fetchPlayableAlbum(matching: key)
                XCTAssertEqual(found?.id, expected?.id, "\(seed) \(key)")
                XCTAssertEqual(found?.title, expected?.title, "\(seed) \(key)")
                XCTAssertEqual(found?.albumArtist, expected?.albumArtist, "\(seed) \(key)")
                XCTAssertEqual(found?.tracks.map(\.id), expected?.tracks.map(\.id), "\(seed) \(key)")
            }
        }
    }
}
