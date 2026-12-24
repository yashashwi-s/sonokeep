import Foundation
import XCTest
@testable import SonoKeepCore

/// Damaged tags can hold any text and the oddest numbers. Every part of the app that calculates with songs must cope with them:
/// Auto DJ, radio, search, smart playlists, insights, editions, credits and sides of a record.
///
/// `SONOKEEP_STRANGE_ROUNDS` runs more rounds.
final class StrangeSongsTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
        mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }
    }

    private static let numbers: [Int?] = [nil, 0, 1, 2, 9, 12, 120, 1_969, 1_999, 2_024, 9_999, -1, -300, Int(Int32.max), Int(Int32.min), .max, .min]
    private static let seconds: [Double] = [0, 0.001, 61, 200, 3_600, 1e9, 1e19, 1e300, .infinity, -5, -.infinity]
    private static let texts = [
        "", " ", "Song", "song", "Song (Remastered 2011)", "Album [Disc 2]", "The", "The Band", "Ann feat. Bob", "日本語", "🎧", "\u{0}", "a\nb",
        "Symphony No. 5 in C minor, Op. 67: I. Allegro", "((((", "- - -", "Various Artists", "ß", String(repeating: "x", count: 3_000), "\u{202E}abc"
    ]
    private static let dates: [Date?] = [nil, Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1.7e9), .distantPast, .distantFuture, Date(timeIntervalSince1970: -1e13)]

    private static func song(_ random: inout Random) -> Track {
        func number() -> Int? { random.pick(numbers) }
        func text() -> String { random.pick(texts) }
        func some() -> [String] { (0..<random.pick([0, 1, 1, 2, 4])).map { _ in text() } }
        var track = Track(filePath: "/m/\(text())\(Int.random(in: 0..<99, using: &random)).flac")
        track.title = text(); track.album = text(); track.artists = some(); track.albumArtists = some(); track.genres = some()
        track.trackNumber = number(); track.trackTotal = number(); track.discNumber = number(); track.discTotal = number()
        track.year = number(); track.originalYear = number(); track.bpm = number()
        track.releaseDate = random.pick([nil, "", "1999", "1999-13-45", "99999999-1-1", "2004-02-29", "-1", "日"])
        track.durationSeconds = random.pick(seconds)
        track.sampleRate = number() ?? 0; track.bitDepth = number() ?? 0; track.bitrateKbps = number() ?? 0; track.channels = number() ?? 0
        track.fileSize = Int64(number() ?? 0)
        track.rating = random.pick([0, 20, 100, -1, 5_000, .max]); track.playCount = number() ?? 0; track.skipCount = number() ?? 0
        track.lastPlayed = random.pick(dates); track.dateAdded = random.pick(dates) ?? Date()
        track.musicalKey = random.pick([nil, "8A", "C#m", "99Z", "", "H"])
        track.composers = some(); track.performers = some(); track.conductors = some(); track.work = random.pick([nil, text()])
        track.movementNumber = number(); track.movementTotal = number()
        track.moods = some(); track.styles = some(); track.comment = text()
        track.replayGainTrackDb = random.pick([nil, -7, 1e300, -.infinity]); track.replayGainAlbumDb = random.pick([nil, -7, .infinity])
        track.dynamicRangeDR = number(); track.peakToLoudnessRatio = random.pick([nil, 9, -.infinity])
        if Bool.random(using: &random) {
            track.cueSheetPath = "/m/a.cue"; track.cueTrackNumber = number()
            track.cueStartSeconds = random.pick(seconds); track.cueEndSeconds = random.pick([nil, random.pick(seconds)])
        }
        track.isLoved = Bool.random(using: &random); track.isCompilation = Bool.random(using: &random)
        // Numbers no real song has are removed when a file is read.
        track.removeImpossibleNumbers()
        return track
    }

    /// Two of them added together were too large for a number, and the app stopped.
    func testAnImpossibleDynamicRangeIsRemoved() {
        let songs = (0..<2).map { index in
            var track = Track(filePath: "/m/\(index).flac", format: .flac)
            track.album = "Album"
            track.dynamicRangeDR = .max
            track.removeImpossibleNumbers()
            return track
        }
        XCTAssertEqual(songs.map(\.dynamicRangeDR), [nil, nil])
        guard songs[0].dynamicRangeDR == nil else { return }
        XCTAssertEqual(CreditsGraphEngine.findAlbumEditions(for: songs[0], in: songs).count, 1)
        var real = songs[0]
        real.dynamicRangeDR = 14
        real.removeImpossibleNumbers()
        XCTAssertEqual(real.dynamicRangeDR, 14)
    }

    func testNoSongIsTooStrange() throws {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_STRANGE_ROUNDS"].flatMap(Int.init) ?? 15
        let start = ProcessInfo.processInfo.environment["SONOKEEP_STRANGE_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + rounds) {
            var random = Random(state: UInt64(round + 1))
            let songs = (0..<Int.random(in: 1...30, using: &random)).map { _ in Self.song(&random) }
            let ids = Set(songs.map(\.id))
            let one = random.pick(songs), other = random.pick(songs)
            func check(_ list: [Track], _ name: String) {
                XCTAssertEqual(Set(list.map(\.id)).count, list.count, "\(name) holds a song twice, round \(round)")
                XCTAssertTrue(ids.isSuperset(of: list.map(\.id)), "\(name), round \(round)")
            }

            let mixer = AutoDJEngine()
            for seed in [AutoDJSeed.track(one.id), .artist(one.artistDisplay), .album(album: one.album, albumArtist: one.albumArtistDisplay), .neverPlayed, .forgottenFavorites, .hiResDiscovery] {
                check(mixer.generateMix(seed: seed, library: songs, count: random.pick([0, 1, 25, -3]), randomSeed: 4), "mix")
            }
            for rule in AutoDJBuiltInRule.allCases { check(AutoDJEngine.tracksForBuiltInRule(rule, in: songs), "rule") }
            for preset in RadioPreset.allCases {
                check(SonicRadioService().generateQueue(preset: preset, seedTrack: one, library: songs, randomSeed: 3).items.map(\.track), "radio \(preset)")
            }
            check(SonicJourneyEngine.buildSonicJourney(from: one, to: other, in: songs).dropFirst().map(\.track), "journey")
            check(SonicJourneyEngine.buildTimeTravelMix(in: songs), "time travel")
            _ = SonicJourneyEngine.albumOfTheDay(in: songs)
            check(SonicJourneyEngine.deepCuts(in: songs), "deep cuts")
            check(SonicJourneyEngine.moodMix(in: songs, targetEnergy: random.pick([0, 1, 0.5]), targetWarmth: 0.4), "mood")
            let flow = HarmonicFlowPlanner.plan(profiles: songs.map { HarmonicTrackProfile(track: $0) }, startingWith: one.id)
            XCTAssertEqual(Set(flow.orderedTrackIDs), ids)
            XCTAssertEqual(flow.orderedTrackIDs.count, songs.count)
            for medium in AlbumSideMedium.allCases {
                let plan = AlbumSessionPlanner.plan(tracks: songs, medium: medium)
                XCTAssertEqual(plan.sides.flatMap(\.trackIDs), plan.orderedTrackIDs, "\(medium)")
                XCTAssertEqual(Set(plan.orderedTrackIDs), ids, "\(medium)")
                _ = plan.glanceLabel(forTrackID: one.id)
            }

            let albums = AlbumGrouper.group(tracks: songs)
            XCTAssertEqual(albums.reduce(0) { $0 + $1.tracks.count }, songs.count)
            _ = AlbumGrouper.groupByReleaseType(tracks: songs)
            _ = ClassicalRepertoireIndex.build(from: songs)
            _ = CollectionFormatSummary.build(from: songs)
            let plays = (0..<20).map { _ in
                PlayHistoryEntry(trackID: random.pick(songs).id, trackTitle: random.pick(Self.texts), artistDisplay: random.pick(Self.texts), album: random.pick(Self.texts),
                                 playedAt: random.pick(Self.dates) ?? Date(), durationPlayedSeconds: random.pick(Self.seconds))
            }
            for period in [InsightsTimePeriod.last30Days, .thisYear, .lastYear, .allTime, .customYear(random.pick([1_999, 0, -5, 99_999_999]))] {
                _ = CollectionInsightsAggregator.compute(period: period, playEvents: plays, libraryTracks: songs)
                _ = period.label()
            }
            _ = ListeningJournalService.groupByDay(plays)
            _ = ListeningJournalService.summarize(plays)
            XCTAssertEqual(ListeningJournalService.importCSV(ListeningJournalService.exportCSV(plays)).count, plays.count, "round \(round)")
            _ = EditionMatcher.findCandidates(for: one, in: songs)
            _ = EditionMatcher.pairAlbums(editionA: songs, editionB: Array(songs.reversed()))
            _ = AlbumLinerDocument.build(albumTitle: one.album, albumArtist: one.albumArtistDisplay, tracks: songs)
            _ = CreditsGraphEngine.explore(for: one, in: songs)
            _ = CreditsGraphEngine.findAlbumEditions(for: one, in: songs)
            let index = FuzzyLibrarySearchIndex(tracks: songs.map { FuzzyTrackRecord(track: $0) })
            for query in Self.texts { _ = index.search(query: query) }
            for tag in VirtualTagDefinition.builtIns { _ = VirtualTagEngine().evaluate(definition: tag, for: one) }
            for mixtape in [one.durationSeconds] { _ = DigitalMixtapeExporter.formatDuration(mixtape) }
            let database = try LibraryDatabase(inMemory: true)
            defer { database.closeSynchronously() }
            let written = expectation(description: "stored")
            Task {
                do {
                    try await database.upsertTracks(songs)
                    let count = try await database.fetchAllTracks().count
                    XCTAssertEqual(count, songs.count)
                } catch { XCTFail("\(error)") }
                written.fulfill()
            }
            wait(for: [written], timeout: 20)
        }
    }
}
