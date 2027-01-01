import XCTest
@testable import SonoKeepCore

/// The album page asks which of its songs has another edition. It goes through the library once for all of them,
/// and has to name the same song as asking for one after the other.
final class EditionSearchTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    func testTheAlbumPageFindsTheSameSongAsAskingForEachOne() {
        var dice = Dice(state: 11)
        // Names and values that are the same after cleaning, nearly the same, or empty.
        let artists = ["Die Ärzte", "die ärzte", "Die Ärzte (2)", "The Beatles", "Beatles", "Ä & B", "a and b", "", "Nina*"]
        let titles = ["Help!", "Help! (2014 Remaster)", "HELP!", "Help", "Für Elise", "Fur Elise", "", "Remaster", "Help! - Mono"]
        let recordings: [String?] = [nil, nil, nil, nil, "", "rec-1", " REC-1 ", "rec-2"]
        let isrcs: [String?] = [nil, nil, nil, nil, "", "GB-AYE-65-00001", "gbaye6500001", "GBAYE"]
        let prints: [String?] = [nil, nil, nil, nil, "", "AQ1", "AQ2"]
        let lengths = [0, 100, 103.9999, 104, 104.0001, 108, 1_000, 1_003.7]
        func song(_ number: Int) -> Track {
            let artist = artists.randomElement(using: &dice)!
            return Track(
                filePath: "/Music/\(number).flac",
                audioFingerprint: prints.randomElement(using: &dice)!,
                format: .flac,
                durationSeconds: lengths.randomElement(using: &dice)!,
                isLossless: true,
                title: titles.randomElement(using: &dice)!,
                artists: artist.isEmpty ? [] : [artist],
                album: "Album",
                albumArtists: Bool.random(using: &dice) ? [artists.randomElement(using: &dice)!] : [],
                isrc: isrcs.randomElement(using: &dice)!,
                musicBrainzRecordingID: recordings.randomElement(using: &dice)!
            )
        }
        var found = 0, later = 0, none = 0
        for round in 0..<1_500 {
            let library = (0..<Int.random(in: 0...14, using: &dice)).map(song)
            var album = Array(library.shuffled(using: &dice).prefix(Int.random(in: 0...6, using: &dice)))
            if round % 5 == 0 { album.append(song(99)) }
            if round % 7 == 0, let same = album.last { album.append(same) }
            let plain = album.firstIndex { !EditionMatcher.findCandidates(for: $0, in: library).isEmpty }
            let once = EditionMatcher.firstWithAnotherEdition(among: album, in: library)
            XCTAssertEqual(once?.id, plain.map { album[$0].id }, "Round \(round)")
            if let plain { if plain == 0 { found += 1 } else { later += 1 } } else { none += 1 }
        }
        // All three ends have to come up, or the comparison says little.
        XCTAssertGreaterThan(min(found, later, none), 100, "\(found) \(later) \(none)")
    }
}
