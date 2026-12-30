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

    /// An MP3 stores no bit depth but is kept with 16. "16-bit" does not show it, so the saved playlist must not either.
    func testASavedBitDepthFilterHoldsTheSongsThatWereShown() {
        func song(_ name: String, _ format: AudioFormat, _ bitDepth: Int) -> Track {
            Track(filePath: "/music/\(name)", format: format, sampleRate: 44_100, bitDepth: bitDepth, durationSeconds: 200,
                  isLossless: format.isLossless, title: name, artists: ["Miles"], album: name, year: 1977)
        }
        let library = [song("cd.flac", .flac, 16), song("large.flac", .flac, 24), song("small.mp3", .mp3, 16),
                       song("one.dsf", .dsf, 1)]
        for bits in [[16], [24], [16, 24], [1]] as [Set<Int>] {
            let focus = CollectionFocusFilter(bitDepths: bits)
            let shown = library.filter { focus.matches($0) }
            let saved = SmartPlaylistEvaluator().evaluate(focus.toSmartPlaylist(name: "Bits"), tracks: library)
            XCTAssertEqual(Set(saved.map(\.title)), Set(shown.map(\.title)), "\(bits)")
        }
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

    func testCollectionFormatSummaryClassicalAndInsightsMatchReferenceOnRandomizedLibrary() {
        struct SplitMix: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }

        var rng = SplitMix(state: 0xC011_EC71_0123)
        let formats: [AudioFormat] = [.flac, .alac, .mp3, .aac, .wav, .dsf, .opus]
        let sampleRates = [0, 44_100, 48_000, 96_000, 192_000]
        let bitDepths = [16, 24]
        let albumVariants = [
            "", "   ", "Kind of Blue", "Kind of Blue (Disc 1)", "Kind of Blue [CD 2]",
            "  Café   Del  Mar  ", "Café Del Mar", "Symphony No. 5", "Live at Village Vanguard (Disc 2 of 2)"
        ]
        let artistVariants = [
            [], ["Miles Davis"], ["  Miles Davis  "], ["Miles Davis feat. John Coltrane"],
            ["Various Artists"], ["J.S. Bach"], ["Béla Bartók"]
        ]
        let composerVariants = [
            [], ["  "], ["Ludwig van Beethoven"], ["Ludwig van Beethoven", "Ludwig van Beethoven"],
            ["  J.S.   Bach  ", "W.A. Mozart"], ["Frédéric Chopin"]
        ]
        let workVariants: [String?] = [nil, "", "   ", "Symphony No. 9", "  Goldberg Variations  "]
        let groupingVariants: [String?] = [nil, "", "   ", "Suite No. 1"]
        let conductors = [[], ["Herbert von Karajan"], ["  Claudio Abbado  "], ["Carlos Kleiber"]]
        let orchestras: [String?] = [nil, "", "Berliner Philharmoniker", "  Wiener Philharmoniker "]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!

        var tracks: [Track] = []
        tracks.reserveCapacity(400)
        for i in 0..<400 {
            let fmt = formats[Int(rng.next() % UInt64(formats.count))]
            let sr = fmt.isDSD ? 2_822_400 : sampleRates[Int(rng.next() % UInt64(sampleRates.count))]
            let bd = fmt.isDSD ? 1 : (fmt.isLossless ? bitDepths[Int(rng.next() % UInt64(bitDepths.count))] : 16)
            let alb = albumVariants[Int(rng.next() % UInt64(albumVariants.count))]
            let art = artistVariants[Int(rng.next() % UInt64(artistVariants.count))]
            let albArt = (i % 3 == 0) ? [] : artistVariants[Int(rng.next() % UInt64(artistVariants.count))]
            let comp = composerVariants[Int(rng.next() % UInt64(composerVariants.count))]
            let work = workVariants[Int(rng.next() % UInt64(workVariants.count))]
            let grp = groupingVariants[Int(rng.next() % UInt64(groupingVariants.count))]
            let cond = conductors[Int(rng.next() % UInt64(conductors.count))]
            let orch = orchestras[Int(rng.next() % UInt64(orchestras.count))]
            let year: Int? = (i % 11 == 0) ? nil : (i % 13 == 0 ? 1400 : 1955 + Int(rng.next() % 72))

            let size = Int64(1_000_000 + (i % 19) * 250_000)
            let isHiRes = fmt.isLossless && (sr > 48_000 || bd > 16)
            let movementNumber: Int? = (i % 3 == 0) ? ((i % 4) + 1) : nil
            let movement: String? = movementNumber.map { "  Mov \($0)  " }
            var t = Track(
                filePath: "/music/test_\(i).\(fmt.rawValue)",
                fileSize: size,
                format: fmt,
                sampleRate: sr,
                bitDepth: bd,
                durationSeconds: Double(60 + (i % 300)),
                isLossless: fmt.isLossless,
                isHiRes: isHiRes,
                artworkHash: (i % 4 == 0) ? nil : "art_\(i % 17)",
                lyricsPlain: (i % 6 == 0) ? "la la la" : nil,
                title: "Track \(i)",
                artists: art,
                album: alb,
                albumArtists: albArt,
                trackNumber: (i % 12) + 1,
                discNumber: (i % 5 == 0) ? 2 : 1,
                year: year,
                grouping: grp,
                isCompilation: (i % 7 == 0),
                composers: comp,
                work: work,
                movement: movement,
                movementNumber: movementNumber,
                conductors: cond,
                orchestra: orch,
                isLoved: (i % 5 == 0)
            )
            t.dynamicRangeDR = (i % 4 == 0) ? nil : (5 + (i % 12))
            tracks.append(t)
        }

        // 1. Verify CollectionFormatSummary against direct uncached reference
        struct RefAcc {
            var trackCount = 0
            var albums = Set<String>()
            var duration = 0.0
            var bytes: Int64 = 0
        }
        var refAllAlbums = Set<String>()
        var refDecade: [Int: RefAcc] = [:]
        var refYear: [Int: RefAcc] = [:]
        var refFormat: [AudioFormat: RefAcc] = [:]
        var refSR: [Int: RefAcc] = [:]
        var refBD: [Int: RefAcc] = [:]
        var refBytes: Int64 = 0
        var refDur = 0.0
        var refLossless = 0, refHiRes = 0, refDSD = 0, refLossy = 0, refLoved = 0, refLyrics = 0
        for tr in tracks {
            let k = "\(AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: tr)))|\(AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: tr.album).baseTitle))"
            if !tr.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { refAllAlbums.insert(k) }
            refBytes += tr.fileSize
            refDur += tr.effectiveDurationSeconds
            if tr.isLossless { refLossless += 1 } else { refLossy += 1 }
            if tr.isHiRes { refHiRes += 1 }
            if tr.format.isDSD { refDSD += 1 }
            if tr.isLoved { refLoved += 1 }
            if tr.hasLyrics { refLyrics += 1 }
            func refBump<K: Hashable>(_ d: inout [K: RefAcc], _ key: K) {
                var a = d[key] ?? RefAcc()
                a.trackCount += 1
                if !tr.album.isEmpty { a.albums.insert(k) }
                a.duration += tr.effectiveDurationSeconds
                a.bytes += tr.fileSize
                d[key] = a
            }
            if let y = tr.year, y >= 1500 && y <= 2200 {
                refBump(&refYear, y)
                refBump(&refDecade, (y / 10) * 10)
            }
            refBump(&refFormat, tr.format)
            if tr.sampleRate > 0 { refBump(&refSR, tr.sampleRate) }
            if let bd = tr.storedBitDepth { refBump(&refBD, bd) }
        }

        let summary = CollectionFormatSummary.build(from: tracks)
        XCTAssertEqual(summary.totalTracks, tracks.count)
        XCTAssertEqual(summary.totalAlbums, refAllAlbums.count)
        XCTAssertEqual(summary.totalBytes, refBytes)
        XCTAssertEqual(summary.totalDurationSeconds, refDur, accuracy: 1e-9)
        XCTAssertEqual(summary.losslessTrackCount, refLossless)
        XCTAssertEqual(summary.hiResTrackCount, refHiRes)
        XCTAssertEqual(summary.dsdTrackCount, refDSD)
        XCTAssertEqual(summary.lossyTrackCount, refLossy)
        XCTAssertEqual(summary.lovedTrackCount, refLoved)
        XCTAssertEqual(summary.lyricsTrackCount, refLyrics)
        XCTAssertEqual(summary.decades.map(\.value), refDecade.keys.sorted(by: >))
        for item in summary.decades {
            let ref = refDecade[item.value]!
            XCTAssertEqual(item.trackCount, ref.trackCount)
            XCTAssertEqual(item.albumCount, ref.albums.count)
            XCTAssertEqual(item.totalBytes, ref.bytes)
            XCTAssertEqual(item.totalDurationSeconds, ref.duration, accuracy: 1e-9)
        }
        XCTAssertEqual(summary.years.map(\.value), refYear.keys.sorted(by: >))
        for item in summary.years {
            XCTAssertEqual(item.albumCount, refYear[item.value]!.albums.count)
            XCTAssertEqual(item.trackCount, refYear[item.value]!.trackCount)
        }
        for item in summary.formats {
            XCTAssertEqual(item.albumCount, refFormat[item.value]!.albums.count)
            XCTAssertEqual(item.trackCount, refFormat[item.value]!.trackCount)
        }
        for item in summary.sampleRates {
            XCTAssertEqual(item.albumCount, refSR[item.value]!.albums.count)
            XCTAssertEqual(item.trackCount, refSR[item.value]!.trackCount)
        }
        for item in summary.bitDepths {
            XCTAssertEqual(item.albumCount, refBD[item.value]!.albums.count)
            XCTAssertEqual(item.trackCount, refBD[item.value]!.trackCount)
        }

        // 2. Verify ClassicalRepertoireIndex determinism, deduplication & ordering
        let classical = ClassicalRepertoireIndex.build(from: tracks)
        let composerNames = classical.map(\.composer)
        XCTAssertEqual(
            composerNames,
            composerNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        )
        for c in classical {
            let workTitles = c.works.map(\.workTitle)
            XCTAssertEqual(workTitles, workTitles.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            XCTAssertEqual(c.recordingCount, c.works.reduce(0) { $0 + $1.recordings.count })
            XCTAssertEqual(c.trackCount, c.works.reduce(0) { $0 + $1.trackCount })
            for w in c.works {
                for idx in 1..<w.recordings.count {
                    let prev = w.recordings[idx - 1]
                    let curr = w.recordings[idx]
                    let py = prev.year ?? Int.max
                    let cy = curr.year ?? Int.max
                    XCTAssertLessThanOrEqual(py, cy)
                    if py == cy {
                        let cCmp = prev.conductor.localizedStandardCompare(curr.conductor)
                        XCTAssertNotEqual(cCmp, .orderedDescending)
                        if cCmp == .orderedSame {
                            XCTAssertNotEqual(prev.album.localizedStandardCompare(curr.album), .orderedDescending)
                        }
                    }
                }
                for rec in w.recordings {
                    XCTAssertEqual(Set(rec.trackIDs).count, rec.trackIDs.count, "Duplicate composer entries must not duplicate movements")
                }
            }
        }

        // 3. Verify CollectionInsightsAggregator across all periods including unmatched events & multi-year spans
        let orphanID = UUID()
        var events: [PlayHistoryEntry] = []
        events.reserveCapacity(600)
        for i in 0..<600 {
            let useOrphan = (i % 15 == 0)
            let tr = tracks[i % tracks.count]
            let daysBack = Int(rng.next() % 1100)
            let playedAt = cal.date(byAdding: .day, value: -daysBack, to: now)!
            events.append(PlayHistoryEntry(
                trackID: useOrphan ? orphanID : tr.id,
                trackTitle: useOrphan ? "Orphan Song" : tr.title,
                artistDisplay: useOrphan ? "  Orphan Artist  " : tr.artistDisplay,
                album: useOrphan ? "Orphan Album (Disc 1)" : tr.album,
                playedAt: playedAt,
                durationPlayedSeconds: (i % 9 == 0) ? 0 : tr.durationSeconds,
                completed: (i % 8 != 0)
            ))
        }

        let periods: [InsightsTimePeriod] = [.allTime, .last30Days, .thisYear, .lastYear, .customYear(2024)]
        let expectedYears = Set([2026] + events.filter(\.completed).map { cal.component(.year, from: $0.playedAt) }).sorted(by: >)
        for period in periods {
            let report = CollectionInsightsAggregator.compute(
                period: period,
                playEvents: events,
                libraryTracks: tracks,
                now: now,
                calendar: cal
            )
            XCTAssertEqual(report.availableYears, expectedYears)
            let cutoff30 = cal.date(byAdding: .day, value: -30, to: now)!
            let upper30 = now.addingTimeInterval(3600)
            let expectedScoped = events.filter { ev in
                guard ev.completed else { return false }
                switch period {
                case .last30Days: return ev.playedAt >= cutoff30 && ev.playedAt <= upper30
                case .thisYear: return cal.component(.year, from: ev.playedAt) == 2026
                case .lastYear: return cal.component(.year, from: ev.playedAt) == 2025
                case .allTime: return true
                case .customYear(let y): return cal.component(.year, from: ev.playedAt) == y
                }
            }
            XCTAssertEqual(report.totalPlays, expectedScoped.count)
            XCTAssertEqual(report.uniqueTracksCount, Set(expectedScoped.map(\.trackID)).count)
        }
    }

    func testCollectionFormatSummaryTreatsBlankAlbumArtistsByFallbackArtist() {
        func makeSong(_ artist: String, albumArtists: [String]) -> Track {
            Track(
                filePath: "/music/\(artist)/\(UUID().uuidString).flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 200,
                isLossless: true,
                title: "Song",
                artists: [artist],
                album: "Greatest Hits",
                albumArtists: albumArtists,
                year: 2000
            )
        }

        for blank in [[" "], [""], ["\t", "  "]] {
            let songs = ["Queen", "Abba", "Blur"].map { makeSong($0, albumArtists: blank) }
            XCTAssertEqual(Set(songs.map { AlbumGrouper.canonicalAlbumKey(for: $0) }).count, 3)

            let summary = CollectionFormatSummary.build(from: songs)
            XCTAssertEqual(summary.totalAlbums, 3, "Album artist \(blank)")
            XCTAssertEqual(summary.formats.first?.albumCount, 3, "Album artist \(blank)")
            XCTAssertEqual(summary.years.first?.albumCount, 3, "Album artist \(blank)")
        }

        let sameArtistBlank = [makeSong("Queen", albumArtists: [" "]), makeSong("Queen", albumArtists: [" "])]
        XCTAssertEqual(CollectionFormatSummary.build(from: sameArtistBlank).totalAlbums, 1)

        let namedShared = [makeSong("Queen", albumArtists: ["Various"]), makeSong("Abba", albumArtists: ["Various"])]
        XCTAssertEqual(CollectionFormatSummary.build(from: namedShared).totalAlbums, 1)
    }
}
