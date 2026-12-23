import Foundation
import XCTest
@testable import SonoKeepCore

final class Wave6DiscoveryTests: XCTestCase {

    // MARK: - 6A: Roon-Style Credits Graph & Album Editions

    func testAlbumEditionsGroupsPressingsAndRanksAudiophileQuality() {
        let origCD = Track(
            filePath: "/music/dsotm-cd/01.flac", format: .flac, sampleRate: 44_100, bitDepth: 16,
            durationSeconds: 240, isLossless: true, dynamicRangeDR: 11,
            title: "Time", artists: ["Pink Floyd"], album: "The Dark Side of the Moon", albumArtists: ["Pink Floyd"], trackNumber: 1, year: 1973
        )
        let remasterHiRes = Track(
            filePath: "/music/dsotm-2496/01.flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
            durationSeconds: 240, isLossless: true, isHiRes: true, dynamicRangeDR: 13,
            title: "Time", artists: ["Pink Floyd"], album: "The Dark Side of the Moon (2011 Remaster)", albumArtists: ["Pink Floyd"], trackNumber: 1, year: 2011
        )
        let lossyDeluxe = Track(
            filePath: "/music/dsotm-mp3/01.mp3", format: .mp3, sampleRate: 44_100, bitDepth: 16,
            durationSeconds: 240, isLossless: false, dynamicRangeDR: 7,
            title: "Time", artists: ["Pink Floyd"], album: "The Dark Side of the Moon [Deluxe Edition]", albumArtists: ["Pink Floyd"], trackNumber: 1, year: 2011
        )
        let unrelated = Track(
            filePath: "/music/other/01.flac", format: .flac, sampleRate: 44_100, bitDepth: 16,
            durationSeconds: 200, isLossless: true,
            title: "Animals", artists: ["Pink Floyd"], album: "Animals", albumArtists: ["Pink Floyd"], trackNumber: 1, year: 1977
        )

        let editions = CreditsGraphEngine.findAlbumEditions(for: origCD, in: [origCD, remasterHiRes, lossyDeluxe, unrelated])
        XCTAssertEqual(editions.count, 3)
        XCTAssertTrue(editions[0].isHiRes, "Hi-Res lossless edition should rank #1")
        XCTAssertEqual(editions[0].averageDR, 13.0)
        XCTAssertFalse(editions[2].isLossless, "Lossy MP3 edition should rank last")
    }

    func testCreditsGraphFindsCollaboratorsSameLabelSameComposerAndYearCohort() {
        let focal = Track(
            filePath: "/m/1.flac", format: .flac, title: "So What",
            artists: ["Miles Davis"], album: "Kind of Blue", albumArtists: ["Miles Davis"],
            genres: ["Jazz"], year: 1959, recordLabel: "Columbia",
            composers: ["Miles Davis"], performers: ["Bill Evans", "John Coltrane"]
        )
        let collab = Track(
            filePath: "/m/2.flac", format: .flac, title: "Waltz for Debby",
            artists: ["Bill Evans Trio"], album: "Waltz for Debby", albumArtists: ["Bill Evans Trio"],
            genres: ["Jazz"], year: 1961, recordLabel: "Riverside",
            composers: ["Bill Evans"], performers: ["Bill Evans"]
        )
        let sameLabel = Track(
            filePath: "/m/3.flac", format: .flac, title: "Take Five",
            artists: ["Dave Brubeck Quartet"], album: "Time Out", albumArtists: ["Dave Brubeck Quartet"],
            genres: ["Jazz"], year: 1959, recordLabel: "Columbia",
            composers: ["Paul Desmond"]
        )
        let sameComposer = Track(
            filePath: "/m/4.flac", format: .flac, title: "All Blues (Live)",
            artists: ["Chet Baker"], album: "Chet in Paris", albumArtists: ["Chet Baker"],
            genres: ["Jazz"], year: 1988, recordLabel: "EmArcy",
            composers: ["Miles Davis"]
        )

        let report = CreditsGraphEngine.explore(for: focal, in: [focal, collab, sameLabel, sameComposer])
        XCTAssertTrue(report.appearsOn.contains(where: { $0.track.id == collab.id && $0.sharedEntity == "Bill Evans" }))
        XCTAssertTrue(report.sameLabel.contains(where: { $0.track.id == sameLabel.id }))
        XCTAssertTrue(report.sameComposer.contains(where: { $0.track.id == sameComposer.id }))
        XCTAssertTrue(report.sameYearCohort.contains(where: { $0.track.id == sameLabel.id }))
    }

    // MARK: - 6B: Sonic Journey, Time-Travel, Album of the Day, Deep Cuts & Mood Quadrant

    func testSonicJourneyFindsSmoothSteppingStonePath() {
        let start = Track(filePath: "/a.flac", title: "Ambient Intro", artists: ["A"], genres: ["Ambient"], year: 1995, bpm: 65, moods: ["Calm"])
        let bridge = Track(filePath: "/b.flac", title: "Downtempo Groove", artists: ["B"], genres: ["Ambient", "Electronic"], year: 2002, bpm: 100, moods: ["Warm"])
        let dest = Track(filePath: "/c.flac", title: "Peak Techno", artists: ["C"], genres: ["Electronic", "Techno"], year: 2010, bpm: 136, moods: ["Energetic"])
        let outlier = Track(filePath: "/d.flac", title: "Death Metal", artists: ["D"], genres: ["Metal"], year: 1985, bpm: 195, moods: ["Intense"])

        let journey = SonicJourneyEngine.buildSonicJourney(
            from: start,
            to: dest,
            in: [start, bridge, dest, outlier],
            maxIntermediateHops: 3
        )
        XCTAssertEqual(journey.first?.track.id, start.id)
        XCTAssertEqual(journey.last?.track.id, dest.id)
        XCTAssertTrue(journey.contains(where: { $0.track.id == bridge.id }), "Squared-distance pathfinder must select the smooth intermediate bridge track")
        XCTAssertFalse(journey.contains(where: { $0.track.id == outlier.id }))
    }

    func testTimeTravelAlbumOfTheDayDeepCutsAndMoodQuadrant() {
        let t1970 = Track(filePath: "/1.flac", format: .flac, isLossless: true, title: "Acoustic Folk", artists: ["Artist A"], album: "Golden Folk", albumArtists: ["Artist A"], genres: ["Folk", "Acoustic"], trackNumber: 1, year: 1970, bpm: 78, rating: 90, playCount: 10)
        let t1970Cut = Track(filePath: "/2.flac", format: .flac, isLossless: true, title: "Hidden Gem", artists: ["Artist A"], album: "Golden Folk", albumArtists: ["Artist A"], genres: ["Folk", "Acoustic"], trackNumber: 2, year: 1970, bpm: 80, rating: 100, playCount: 1)
        let t1970Mid = Track(filePath: "/3.flac", format: .flac, isLossless: true, title: "Track 3", artists: ["Artist A"], album: "Golden Folk", albumArtists: ["Artist A"], genres: ["Folk"], trackNumber: 3, year: 1970, bpm: 84, rating: 80, playCount: 8)
        let t1970End = Track(filePath: "/4.flac", format: .flac, isLossless: true, title: "Track 4", artists: ["Artist A"], album: "Golden Folk", albumArtists: ["Artist A"], genres: ["Folk"], trackNumber: 4, year: 1970, bpm: 82, rating: 80, playCount: 9)
        let t2022 = Track(filePath: "/5.flac", format: .flac, isLossless: true, title: "Neon Synth", artists: ["Artist B"], album: "Cyber Pulse", albumArtists: ["Artist B"], genres: ["Electronic", "Techno"], trackNumber: 1, year: 2022, bpm: 138, rating: 85, playCount: 0)

        let library = [t2022, t1970, t1970Cut, t1970Mid, t1970End]

        // Time-Travel ascending order + artist cap
        let timeTravel = SonicJourneyEngine.buildTimeTravelMix(in: library, ascending: true, maxPerArtist: 2)
        XCTAssertEqual(timeTravel.first?.year, 1970)
        XCTAssertEqual(timeTravel.last?.year, 2022)
        XCTAssertEqual(timeTravel.filter { $0.primaryArtist == "Artist A" }.count, 2)

        // Album of the Day deterministic for same date
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        let spot1 = SonicJourneyEngine.albumOfTheDay(in: library, date: date)
        let spot2 = SonicJourneyEngine.albumOfTheDay(in: library, date: date)
        XCTAssertNotNil(spot1)
        XCTAssertEqual(spot1, spot2)
        XCTAssertEqual(spot1?.albumTitle, "Golden Folk")

        // Deep Cuts resurfaces underplayed track on played album
        let cuts = SonicJourneyEngine.deepCuts(in: library)
        XCTAssertEqual(cuts.first?.id, t1970Cut.id)

        // 2D Mood Quadrant distinguishes high-energy electronic vs calm acoustic
        let highEnergyMatches = SonicJourneyEngine.moodQuadrantTracks(in: library, targetEnergy: 0.95, targetWarmth: 0.95, limit: 2)
        XCTAssertEqual(highEnergyMatches.first?.id, t2022.id)
        let calmWarmMatches = SonicJourneyEngine.moodQuadrantTracks(in: library, targetEnergy: 0.10, targetWarmth: 0.10, limit: 2)
        XCTAssertEqual(calmWarmMatches.first?.album, "Golden Folk")
    }

    /// 60 years of songs, ten a year.
    private func manyYears() -> [Track] {
        (0..<600).map { i in
            Track(
                filePath: "/y/\(i).flac", format: .flac, durationSeconds: 200, isLossless: true, title: "Song \(i)",
                artists: ["Artist \(i)"], album: "Album \(i / 10)", albumArtists: ["Band \(i / 10)"],
                trackNumber: i % 10 + 1, year: 1960 + i / 10
            )
        }
    }

    func testTimeTravelReachesFromTheFirstToTheLastYear() {
        let library = manyYears()
        for ascending in [true, false] {
            let years = SonicJourneyEngine.buildTimeTravelMix(in: library, ascending: ascending, limit: 40).compactMap(\.year)
            XCTAssertEqual(years.count, 40)
            XCTAssertEqual(years, ascending ? years.sorted() : years.sorted(by: >))
            XCTAssertEqual(Set([years.first, years.last]), [1960, 2019])
            XCTAssertEqual(Set(years.map { $0 / 10 }).count, 6, "Every decade has a part")
        }
        // Fewer years than songs asked for: every year has a part.
        let short = SonicJourneyEngine.buildTimeTravelMix(in: library.filter { $0.year! < 1970 }, limit: 40).compactMap(\.year)
        XCTAssertEqual(short.count, 40)
        XCTAssertEqual(Set(short).count, 10)
    }

    func testTheAlbumOfTheDayStaysUntilMidnightWhereThePersonIs() throws {
        var library = manyYears()
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        // 23 December 2026, 00:30 and 23:30 in India. The first is still the 22nd in London.
        let morning = Date(timeIntervalSince1970: 1_797_966_000)
        let night = morning.addingTimeInterval(23 * 3_600)
        let first = try XCTUnwrap(SonicJourneyEngine.albumOfTheDay(in: library, date: morning, timeZone: zone))
        XCTAssertEqual(first.dateKey, "2026-12-23")
        XCTAssertEqual(first.trackIDs.count, 10)

        // Playing it doesn't change it.
        for index in library.indices where first.trackIDs.contains(library[index].id) {
            library[index].playCount = 1
            library[index].lastPlayed = morning.addingTimeInterval(600)
        }
        let later = SonicJourneyEngine.albumOfTheDay(in: library.shuffled(), date: night, timeZone: zone)
        XCTAssertEqual(later?.albumTitle, first.albumTitle)

        // A month has a month of albums.
        let month = (0..<30).compactMap {
            SonicJourneyEngine.albumOfTheDay(in: library, date: morning.addingTimeInterval(Double($0) * 86_400), timeZone: zone)?.albumTitle
        }
        XCTAssertGreaterThan(Set(month).count, 18)
    }

    func testAMoodMixIsAnotherOneEveryTime() {
        var library = manyYears()
        for index in library.indices { library[index].genres = [index % 2 == 0 ? "Techno" : "Acoustic"] }
        let mixes = (0..<3).map { _ in SonicJourneyEngine.moodMix(in: library, targetEnergy: 0.9, targetWarmth: 0.9, limit: 30) }
        XCTAssertEqual(mixes.map(\.count), [30, 30, 30])
        XCTAssertGreaterThan(Set(mixes.map { $0.map(\.id) }).count, 1)
        XCTAssertTrue(mixes.joined().allSatisfy { $0.genres == ["Techno"] })
    }

    func testDiscoveryIsQuickInALargeLibrary() {
        let genres = ["Rock", "Jazz", "Electronic", "Folk", "Hip-Hop", "Classical", "Ambient", "Pop"]
        var library: [Track] = []
        library.reserveCapacity(50_000)
        for i in 0..<50_000 {
            let albumNumber: Int = i / 12
            let albumArtist: String = "Artist \(albumNumber % 3_000)"
            let year: Int = 1950 + i % 75
            let bpm: Int = 60 + i % 120
            library.append(Track(
                filePath: "/big/\(i).flac", format: .flac, durationSeconds: 200, isLossless: true, title: "Song number \(i)",
                artists: ["Artist \(i % 3_000)"], album: "Album \(albumNumber)", albumArtists: [albumArtist],
                genres: [genres[i % genres.count]], trackNumber: i % 12 + 1, year: year, bpm: bpm
            ))
        }
        func seconds(_ work: () -> Void) -> Double {
            let start = Date()
            work()
            return Date().timeIntervalSince(start)
        }
        let times = [
            "mood": seconds { _ = SonicJourneyEngine.moodQuadrantTracks(in: library, targetEnergy: 0.5, targetWarmth: 0.5) },
            "day": seconds { _ = SonicJourneyEngine.albumOfTheDay(in: library) },
            "journey": seconds { _ = SonicJourneyEngine.buildSonicJourney(from: library[0], to: library[40_003], in: library) },
            "years": seconds { _ = SonicJourneyEngine.buildTimeTravelMix(in: library) },
            "credits": seconds { _ = CreditsGraphEngine.explore(for: library[77], in: library) }
        ]
        print("Discovery with 50,000 songs:", times.mapValues { ($0 * 1_000).rounded() })
        // Debug builds are several times slower than the app, and GitHub's Intel Macs are three times slower again.
        #if arch(x86_64)
        let limit = 18.0
        #else
        let limit = 6.0
        #endif
        for (name, time) in times { XCTAssertLessThan(time, limit, name) }
    }
}
