import XCTest
@testable import SonoKeepCore

final class CollectionIntelligenceTests: XCTestCase {

    func testClassicalRepertoireIndexGroupsComposerWorkRecordingAndMovementsDeterministically() {
        let m2 = Track(
            filePath: "/music/beethoven/karajan/02.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 610,
            isLossless: true,
            isHiRes: true,
            title: "Track 2",
            artists: ["Berliner Philharmoniker"],
            album: "Beethoven: Symphony No. 9",
            albumArtists: ["Herbert von Karajan"],
            year: 1963,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            movement: "II. Molto vivace",
            movementNumber: 2,
            movementTotal: 4,
            conductors: ["Herbert von Karajan"],
            orchestra: "Berliner Philharmoniker"
        )
        let m1 = Track(
            filePath: "/music/beethoven/karajan/01.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 920,
            isLossless: true,
            isHiRes: true,
            title: "Track 1",
            artists: ["Berliner Philharmoniker"],
            album: "Beethoven: Symphony No. 9",
            albumArtists: ["Herbert von Karajan"],
            year: 1963,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            movement: "I. Allegro ma non troppo",
            movementNumber: 1,
            movementTotal: 4,
            conductors: ["Herbert von Karajan"],
            orchestra: "Berliner Philharmoniker"
        )
        let altRecording = Track(
            filePath: "/music/beethoven/abbado/01.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 900,
            isLossless: true,
            isHiRes: false,
            title: "Abbado I",
            artists: ["Berliner Philharmoniker"],
            album: "Beethoven: Symphonies (Live)",
            albumArtists: ["Claudio Abbado"],
            year: 2000,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            movement: "I. Allegro ma non troppo",
            movementNumber: 1,
            movementTotal: 4,
            conductors: ["Claudio Abbado"],
            orchestra: "Berliner Philharmoniker"
        )

        let index = ClassicalRepertoireIndex.build(from: [m2, altRecording, m1])
        XCTAssertEqual(index.count, 1)
        let beethoven = index[0]
        XCTAssertEqual(beethoven.composer, "Ludwig van Beethoven")
        XCTAssertEqual(beethoven.works.count, 1)
        XCTAssertEqual(beethoven.recordingCount, 2)

        let sym9 = beethoven.works[0]
        XCTAssertEqual(sym9.recordings.count, 2)
        // Earlier year (1963 Karajan) sorted before 2000 Abbado
        XCTAssertEqual(sym9.recordings[0].conductor, "Herbert von Karajan")
        XCTAssertEqual(sym9.recordings[0].movements.map(\.trackID), [m1.id, m2.id])
        XCTAssertTrue(sym9.recordings[0].isHiRes)
        XCTAssertEqual(sym9.recordings[1].conductor, "Claudio Abbado")
    }

    func testCollectionFocusFilterMatchesAndExportsIdenticalSmartPlaylist() {
        let t1 = Track(
            filePath: "/music/1975_hires.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 300,
            isLossless: true,
            isHiRes: true,
            title: "Analog Tape",
            artists: ["Miles"],
            album: "Sessions 75",
            year: 1975,
            isLoved: true
        )
        let t2 = Track(
            filePath: "/music/1984_dsd.dsf",
            format: .dsf,
            sampleRate: 2_822_400,
            bitDepth: 1,
            durationSeconds: 260,
            isLossless: true,
            isHiRes: true,
            title: "Pure DSD",
            artists: ["Miles"],
            album: "SACD 84",
            year: 1984,
            isLoved: false
        )
        let t3 = Track(
            filePath: "/music/1977_mp3.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 200,
            isLossless: false,
            isHiRes: false,
            title: "Compressed",
            artists: ["Miles"],
            album: "Radio 77",
            year: 1977,
            isLoved: true
        )
        let library = [t1, t2, t3]

        let summary = CollectionFormatSummary.build(from: library)
        XCTAssertEqual(summary.totalTracks, 3)
        XCTAssertEqual(summary.losslessTrackCount, 2)
        XCTAssertEqual(summary.hiResTrackCount, 2)
        XCTAssertEqual(summary.dsdTrackCount, 1)
        XCTAssertEqual(summary.decades.map(\.value), [1980, 1970])

        let focus = CollectionFocusFilter(
            decades: [1970],
            formats: [.flac],
            sampleRatesHz: [96_000],
            onlyHiRes: true,
            onlyLoved: true
        )
        let directMatches = library.filter { focus.matches($0) }
        XCTAssertEqual(directMatches.map(\.id), [t1.id])

        let smart = focus.toSmartPlaylist(name: "70s Hi-Res Loved")
        let evaluator = SmartPlaylistEvaluator()
        let evaluated = evaluator.evaluate(smart, tracks: library)
        XCTAssertEqual(evaluated.map(\.id), directMatches.map(\.id), "Exported Smart Playlist must evaluate identically to CollectionFocusFilter")

        let dsdFocus = CollectionFocusFilter(onlyDSD: true)
        let dsdSmart = dsdFocus.toSmartPlaylist()
        let evaluatedDSD = evaluator.evaluate(dsdSmart, tracks: library)
        XCTAssertEqual(evaluatedDSD.map(\.id), [t2.id])
    }

    func testCollectionInsightsAggregatorScopesPeriodsAndComputesPurityAndDR() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
        let tenDaysAgo = cal.date(byAdding: .day, value: -10, to: now)!
        let lastYearDate = cal.date(from: DateComponents(year: 2025, month: 11, day: 20, hour: 20))!

        let t1 = Track(
            filePath: "/music/a.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 240,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 13,
            title: "Blue",
            artists: ["Joni Mitchell"],
            album: "Blue",
            albumArtists: ["Joni Mitchell"],
            year: 1971
        )
        let t2 = Track(
            filePath: "/music/b.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 180,
            isLossless: false,
            isHiRes: false,
            dynamicRangeDR: 8,
            title: "Retro",
            artists: ["Other"],
            album: "Oldies",
            albumArtists: ["Other"],
            year: 1995
        )

        let events = [
            PlayHistoryEntry(trackID: t1.id, trackTitle: t1.title, artistDisplay: "Joni Mitchell", album: "Blue", playedAt: tenDaysAgo, durationPlayedSeconds: 240, completed: true),
            PlayHistoryEntry(trackID: t1.id, trackTitle: t1.title, artistDisplay: "Joni Mitchell", album: "Blue", playedAt: tenDaysAgo, durationPlayedSeconds: 240, completed: true),
            PlayHistoryEntry(trackID: t2.id, trackTitle: t2.title, artistDisplay: "Other", album: "Oldies", playedAt: lastYearDate, durationPlayedSeconds: 180, completed: true),
            PlayHistoryEntry(trackID: t2.id, trackTitle: t2.title, artistDisplay: "Other", album: "Oldies", playedAt: tenDaysAgo, durationPlayedSeconds: 20, completed: false)
        ]

        let recent = CollectionInsightsAggregator.compute(period: .last30Days, playEvents: events, libraryTracks: [t1, t2], now: now, calendar: cal)
        XCTAssertEqual(recent.totalPlays, 2)
        XCTAssertEqual(recent.topArtists.first?.artist, "Joni Mitchell")
        XCTAssertEqual(recent.purity.losslessPercent, 100.0, accuracy: 0.01)
        XCTAssertEqual(recent.averageDR14 ?? 0, 13.0, accuracy: 0.01)
        XCTAssertEqual(recent.availableYears, [2026, 2025])

        let allTime = CollectionInsightsAggregator.compute(period: .allTime, playEvents: events, libraryTracks: [t1, t2], now: now, calendar: cal)
        XCTAssertEqual(allTime.totalPlays, 3)
        XCTAssertEqual(allTime.uniqueArtistsCount, 2)
    }
}
