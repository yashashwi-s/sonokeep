import XCTest
@testable import SonoKeepCore

final class SmartPlaylistEvaluatorTests: XCTestCase {
    private let evaluator = SmartPlaylistEvaluator()
    private let refDate = Date(timeIntervalSince1970: 1_750_000_000)

    private func makeAlbumTracks(
        album: String,
        artist: String,
        genre: String,
        year: Int,
        trackCount: Int,
        fileSizeMB: Int64 = 30,
        durationSec: Double = 240,
        ratingForFirst: Int = 100,
        ratingForRest: Int = 40,
        isOffline: Bool = false,
        lastPlayedDaysAgo: Double? = nil
    ) -> [Track] {
        let lastPlayed: Date? = lastPlayedDaysAgo.map { refDate.addingTimeInterval(-$0 * 86400.0) }
        var tracks: [Track] = []
        for num in 1...trackCount {
            let track = Track(
                filePath: "/music/\(artist)/\(album)/\(num).flac",
                isOffline: isOffline,
                fileSize: fileSizeMB * 1_048_576,
                dateAdded: refDate.addingTimeInterval(-Double(num) * 86400.0),
                format: .flac,
                sampleRate: 96000,
                bitDepth: 24,
                durationSeconds: durationSec,
                isLossless: true,
                title: "\(album) Track \(num)",
                artists: [artist],
                album: album,
                albumArtists: [artist],
                genres: [genre],
                trackNumber: num,
                discNumber: 1,
                year: year,
                rating: num == 1 ? ratingForFirst : ratingForRest,
                playCount: num == 1 ? 10 : 1,
                lastPlayed: lastPlayed
            )
            tracks.append(track)
        }
        return tracks
    }

    func testNestedBooleanRulesDatesAndVirtualTags() {
        let recent = Track(
            filePath: "/m/1.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            isLossless: true,
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            genres: ["Jazz", "Modal"],
            year: 1959,
            customFields: ["mood_tag": ["Nocturnal"]],
            rating: 100,
            playCount: 15,
            lastPlayed: refDate.addingTimeInterval(-3 * 86400.0)
        )
        let staleFavorite = Track(
            filePath: "/m/2.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            isLossless: true,
            title: "Naima",
            artists: ["John Coltrane"],
            album: "Giant Steps",
            genres: ["Jazz"],
            year: 1960,
            rating: 90,
            playCount: 20,
            lastPlayed: refDate.addingTimeInterval(-120 * 86400.0)
        )
        let offlineTrack = Track(
            filePath: "/m/3.flac",
            isOffline: true,
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            isLossless: true,
            title: "Offline Classic",
            artists: ["Miles Davis"],
            album: "Sketches",
            genres: ["Jazz"],
            year: 1960,
            rating: 100,
            playCount: 5,
            lastPlayed: refDate.addingTimeInterval(-2 * 86400.0)
        )

        // Nested: (genre contains "Jazz") AND ((virtual:decade == "1950s" AND lastPlayed inLastDays 7) OR (lastPlayed notInLastDays 90 AND rating >= 80))
        let branch1 = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .virtualTag, fieldKey: "decade", op: .equals, value: "1950s")),
            .predicate(SmartRulePredicate(field: .lastPlayed, op: .inLastDays, value: "7")),
            .predicate(SmartRulePredicate(field: .customField, fieldKey: "mood_tag", op: .equals, value: "Nocturnal"))
        ])
        let branch2 = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .lastPlayed, op: .notInLastDays, value: "90")),
            .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))
        ])
        let root = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .genre, op: .contains, value: "Jazz")),
            .group(SmartRuleGroup(matchMode: .any, children: [.group(branch1), .group(branch2)]))
        ])

        let playlist = SmartPlaylist(
            name: "Deep Jazz Mix",
            rootGroup: root,
            sortBy: .year,
            sortAscending: true,
            excludeOffline: true
        )

        let results = evaluator.evaluate(playlist, tracks: [recent, staleFavorite, offlineTrack], referenceDate: refDate)
        XCTAssertEqual(results.map(\.id), [recent.id, staleFavorite.id])
    }

    func testWholeAlbumsModeAndLimits() {
        let albumA = makeAlbumTracks(album: "Album Alpha", artist: "Artist A", genre: "Jazz", year: 1965, trackCount: 4, fileSizeMB: 25, durationSec: 300, ratingForFirst: 100, ratingForRest: 20)
        let albumB = makeAlbumTracks(album: "Album Beta", artist: "Artist B", genre: "Jazz", year: 1972, trackCount: 4, fileSizeMB: 25, durationSec: 300, ratingForFirst: 100, ratingForRest: 20)
        let albumC = makeAlbumTracks(album: "Album Gamma", artist: "Artist C", genre: "Jazz", year: 1980, trackCount: 4, fileSizeMB: 25, durationSec: 300, ratingForFirst: 100, ratingForRest: 20)
        let all = (albumA + albumB + albumC).shuffled()

        // Rule only matches track #1 of each album (rating == 100), but wholeAlbumsMode pulls ALL 4 tracks per matched album!
        let onlyFiveStar = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .rating, op: .equals, value: "100"))
        ])

        // Limit: 2 albums -> exactly 8 tracks, ordered by disc/track inside each album
        let twoAlbums = SmartPlaylist(
            name: "Two Full Albums",
            rootGroup: onlyFiveStar,
            sortBy: .year,
            sortAscending: true,
            limit: SmartPlaylistLimit(amount: 2, unit: .albums),
            wholeAlbumsMode: true
        )
        let resAlbums = evaluator.evaluate(twoAlbums, tracks: all, referenceDate: refDate)
        XCTAssertEqual(resAlbums.count, 8)
        XCTAssertEqual(resAlbums.prefix(4).map(\.album), Array(repeating: "Album Alpha", count: 4))
        XCTAssertEqual(resAlbums.prefix(4).compactMap(\.trackNumber), [1, 2, 3, 4])
        XCTAssertEqual(resAlbums.suffix(4).map(\.album), Array(repeating: "Album Beta", count: 4))

        // Limit: 10 tracks in wholeAlbumsMode -> 2 full albums = 8 tracks (does NOT split 3rd album!)
        let tenTracksWhole = SmartPlaylist(
            name: "Whole Albums Under 10 Tracks",
            rootGroup: onlyFiveStar,
            sortBy: .year,
            sortAscending: true,
            limit: SmartPlaylistLimit(amount: 10, unit: .tracks),
            wholeAlbumsMode: true
        )
        XCTAssertEqual(evaluator.evaluate(tenTracksWhole, tracks: all, referenceDate: refDate).count, 8)

        // Limit: 25 minutes (each album is 4 * 5 = 20 min) -> 1 album = 4 tracks
        let minLimit = SmartPlaylist(
            name: "25 Min Whole",
            rootGroup: onlyFiveStar,
            sortBy: .year,
            sortAscending: true,
            limit: SmartPlaylistLimit(amount: 25, unit: .minutes),
            wholeAlbumsMode: true
        )
        XCTAssertEqual(evaluator.evaluate(minLimit, tracks: all, referenceDate: refDate).count, 4)

        // Limit: 220 MB (each album is 4 * 25 = 100 MB) -> 2 albums = 8 tracks
        let mbLimit = SmartPlaylist(
            name: "220 MB Whole",
            rootGroup: onlyFiveStar,
            sortBy: .year,
            sortAscending: true,
            limit: SmartPlaylistLimit(amount: 220, unit: .megabytes),
            wholeAlbumsMode: true
        )
        XCTAssertEqual(evaluator.evaluate(mbLimit, tracks: all, referenceDate: refDate).count, 8)

        // Non-whole-albums mode: exact track limit & megabytes limit
        let plainLimit = SmartPlaylist(
            name: "Plain 5 Tracks",
            rootGroup: SmartRuleGroup(),
            sortBy: .album,
            sortAscending: true,
            limit: SmartPlaylistLimit(amount: 5, unit: .tracks),
            wholeAlbumsMode: false
        )
        XCTAssertEqual(evaluator.evaluate(plainLimit, tracks: all, referenceDate: refDate).count, 5)
    }

    /// "60 minutes, newest first" was empty for as long as the newest song was a mix of two hours.
    func testASongLongerThanTheLimitDoesNotKeepTheOthersOut() {
        func song(_ name: String, minutes: Double, megabytes: Int64) -> Track {
            Track(filePath: "/m/\(name).flac", fileSize: megabytes * 1_048_576, format: .flac, durationSeconds: minutes * 60, title: name)
        }
        let tracks = [song("A Mix", minutes: 120, megabytes: 1_500), song("B", minutes: 25, megabytes: 300),
                      song("C", minutes: 30, megabytes: 400), song("D", minutes: 20, megabytes: 200)]
        for (limit, titles) in [(SmartPlaylistLimit(amount: 60, unit: .minutes), ["B", "C"]),
                                (SmartPlaylistLimit(amount: 800, unit: .megabytes), ["B", "C"]),
                                (SmartPlaylistLimit(amount: 1, unit: .gigabytes), ["B", "C", "D"]),
                                (SmartPlaylistLimit(amount: 10, unit: .minutes), [])] {
            let playlist = SmartPlaylist(name: "An Hour", sortBy: .title, sortAscending: true, limit: limit)
            let found = SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks)
            XCTAssertEqual(found.map(\.title), titles, "\(limit.amount) \(limit.unit)")
        }
    }

    /// The Mac draws from its whole library, the phone from the songs it has. Both have to find the same ones.
    func testARandomDrawIsTheSameAmongFewerSongs() {
        let tracks = (0..<60).map { Track(filePath: "/m/\($0).flac", format: .flac, title: "Song \($0)", album: "Album \($0 / 4)", albumArtists: ["A"]) }
        let evaluator = SmartPlaylistEvaluator()
        for wholeAlbums in [false, true] {
            let playlist = SmartPlaylist(
                name: "Surprise", sortBy: .random,
                limit: SmartPlaylistLimit(amount: wholeAlbums ? 2 : 5, unit: wholeAlbums ? .albums : .tracks), wholeAlbumsMode: wholeAlbums
            )
            let onMac = evaluator.evaluate(playlist, tracks: tracks, randomSeed: playlist.syncRandomSeed).map(\.id)
            XCTAssertEqual(onMac.count, wholeAlbums ? 8 : 5)
            let more = tracks.enumerated().filter { onMac.contains($1.id) || $0 / 4 % 3 == 0 }.map(\.element)
            let onPhone = evaluator.evaluate(playlist, tracks: Array(more.reversed()), randomSeed: playlist.syncRandomSeed).map(\.id)
            XCTAssertEqual(onPhone, onMac)
        }
    }

    /// The app draws all playlists with one seed, so that they stand still. Two of "25 random songs" then held the same 25.
    /// A rule about another playlist still means the songs that are on its page.
    func testTwoRandomPlaylistsHoldDifferentSongs() throws {
        let tracks = (0..<400).map { Track(filePath: "/m/\($0).flac", format: .flac, title: "Song \($0)", album: "Album \($0 / 4)", albumArtists: ["A"]) }
        let evaluator = SmartPlaylistEvaluator()
        for wholeAlbums in [false, true] {
            let limit = SmartPlaylistLimit(amount: 25, unit: wholeAlbums ? .albums : .tracks)
            let playlists = ["Morning", "Evening"].map { SmartPlaylist(name: $0, sortBy: .random, limit: limit, wholeAlbumsMode: wholeAlbums) }
            let drawn = playlists.map { Set(evaluator.evaluate($0, tracks: tracks, randomSeed: 42).map(\.id)) }
            XCTAssertNotEqual(drawn[0], drawn[1])
            let inMorning = SmartPlaylist(name: "In Morning", rootGroup: SmartRuleGroup(matchMode: .all, children: [
                .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: playlists[0].id.uuidString))
            ]))
            let found = evaluator.evaluate(inMorning, tracks: tracks, randomSeed: 42, smartPlaylists: playlists)
            XCTAssertEqual(Set(found.map(\.id)), drawn[0])
        }
    }

    func testDeterministicRandomAndNonLatinSorting() {
        let tracks = [
            Track(filePath: "/m/10.flac", title: "Symphony No. 10"),
            Track(filePath: "/m/2.flac", title: "Symphony No. 2"),
            Track(filePath: "/m/cafe.flac", title: "Café"),
            Track(filePath: "/m/cage.flac", title: "Cage"),
            Track(filePath: "/m/jp1.flac", title: "あいうえお"),
            Track(filePath: "/m/jp2.flac", title: "かきくけこ")
        ]

        // Natural localizedStandardCompare puts "Symphony No. 2" before "Symphony No. 10", "Café" before "Cage", and "あ..." before "か..."
        let titleSorted = evaluator.evaluate(
            SmartPlaylist(name: "Sorted", sortBy: .title, sortAscending: true),
            tracks: tracks
        )
        let titles = titleSorted.map(\.title)
        XCTAssertTrue(titles.firstIndex(of: "Symphony No. 2")! < titles.firstIndex(of: "Symphony No. 10")!)
        XCTAssertTrue(titles.firstIndex(of: "Café")! < titles.firstIndex(of: "Cage")!)
        XCTAssertTrue(titles.firstIndex(of: "あいうえお")! < titles.firstIndex(of: "かきくけこ")!)

        // Deterministic random sort with identical seed yields identical order
        let randPlaylist = SmartPlaylist(name: "Rand", sortBy: .random)
        let run1 = evaluator.evaluate(randPlaylist, tracks: tracks, randomSeed: 12345).map(\.id)
        let run2 = evaluator.evaluate(randPlaylist, tracks: tracks, randomSeed: 12345).map(\.id)
        XCTAssertEqual(run1, run2)
        XCTAssertEqual(Set(run1), Set(tracks.map(\.id)))
    }

    func testHasReplayGainDynamicRangeAndRegexNotMatchesOperators() {
        let trackRG = Track(
            filePath: "/m/1.flac",
            replayGainTrackDb: -4.5,
            dynamicRangeDR: 14,
            title: "Autumn Leaves",
            artists: ["Bill Evans"],
            comment: "Studio Take"
        )
        let albumRG = Track(
            filePath: "/m/2.flac",
            replayGainAlbumDb: -6.0,
            dynamicRangeDR: 9,
            title: "Waltz for Debby (Live)",
            artists: ["Bill Evans Trio"],
            comment: nil
        )
        let noRGCompressed = Track(
            filePath: "/m/3.mp3",
            dynamicRangeDR: 5,
            title: "Compressed Demo",
            artists: ["Pop Act"],
            comment: "Rough demo"
        )
        let noRGNoDR = Track(
            filePath: "/m/4.mp3",
            dynamicRangeDR: nil,
            title: "Untagged Sketch",
            artists: ["Unknown"],
            comment: nil
        )
        let all = [trackRG, albumRG, noRGCompressed, noRGNoDR]

        // .hasReplayGain
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .hasReplayGain, op: .isTrue), track: $0) }.map(\.id)),
            Set([trackRG.id, albumRG.id])
        )
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .hasReplayGain, op: .isFalse), track: $0) }.map(\.id)),
            Set([noRGCompressed.id, noRGNoDR.id])
        )

        // .dynamicRange across comparison, range, empty, and regex operators
        XCTAssertEqual(
            all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .greaterThanOrEqual, value: "12"), track: $0) }.map(\.id),
            [trackRG.id]
        )
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .between, value: "8", secondaryValue: "14"), track: $0) }.map(\.id)),
            Set([trackRG.id, albumRG.id])
        )
        XCTAssertEqual(
            all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .lessThan, value: "7"), track: $0) }.map(\.id),
            [noRGCompressed.id]
        )
        XCTAssertEqual(
            all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .isEmpty), track: $0) }.map(\.id),
            [noRGNoDR.id]
        )
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .isNotEmpty), track: $0) }.map(\.id)),
            Set([trackRG.id, albumRG.id, noRGCompressed.id])
        )
        XCTAssertEqual(
            all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .regexMatches, value: "^1[0-4]$"), track: $0) }.map(\.id),
            [trackRG.id]
        )
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: SmartRulePredicate(field: .dynamicRange, op: .regexNotMatches, value: "^1[0-4]$"), track: $0) }.map(\.id)),
            Set([albumRG.id, noRGCompressed.id])
        )

        // .regexNotMatches on title, nil comment, and anyText
        let noLive = SmartRulePredicate(field: .title, op: .regexNotMatches, value: "(?i)live")
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: noLive, track: $0) }.map(\.id)),
            Set([trackRG.id, noRGCompressed.id, noRGNoDR.id])
        )

        let noDemoComment = SmartRulePredicate(field: .comment, op: .regexNotMatches, value: "(?i)demo")
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: noDemoComment, track: $0) }.map(\.id)),
            Set([trackRG.id, albumRG.id, noRGNoDR.id]) // nil comments pass regexNotMatches!
        )

        let noDemoAny = SmartRulePredicate(field: .anyText, op: .regexNotMatches, value: "(?i)demo")
        XCTAssertEqual(
            Set(all.filter { evaluator.matches(predicate: noDemoAny, track: $0) }.map(\.id)),
            Set([trackRG.id, albumRG.id, noRGNoDR.id])
        )
    }
}
