import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import SonoKeepCore

final class YearInReviewAndRadioTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestTrack(
        title: String,
        artist: String = "Artist",
        album: String = "Album",
        genre: String = "Jazz",
        year: Int? = 2001,
        releaseDate: String? = nil,
        format: AudioFormat = .flac,
        isLossless: Bool = true,
        isHiRes: Bool = false,
        dr: Int? = 12,
        rating: Int = 80,
        playCount: Int = 0,
        lastPlayed: Date? = nil,
        isLoved: Bool = false,
        dateAdded: Date = Date(),
        artworkHash: String? = nil,
        customFields: [String: [String]] = [:],
        isCompilation: Bool = false,
        durationSeconds: Double = 240
    ) -> Track {
        Track(
            filePath: "/Music/\(artist)/\(album)/\(title).\(format.defaultFileExtension)",
            dateAdded: dateAdded,
            format: format,
            sampleRate: isHiRes ? 96_000 : 44_100,
            bitDepth: isHiRes ? 24 : 16,
            durationSeconds: durationSeconds,
            isLossless: isLossless,
            isHiRes: isHiRes,
            dynamicRangeDR: dr,
            artworkHash: artworkHash,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: [genre],
            year: year,
            releaseDate: releaseDate,
            isCompilation: isCompilation,
            customFields: customFields,
            rating: rating,
            playCount: playCount,
            lastPlayed: lastPlayed,
            isLoved: isLoved
        )
    }

    private func makeSolidPNGArtwork(r: CGFloat, g: CGFloat, b: CGFloat, size: Int = 128) -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: cs, components: [r, g, b, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let img = ctx.makeImage()!

        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private func makeVector(primaryDim: Int, secondaryDim: Int = 0, secondaryWeight: Float = 0.2) -> SonicFeatureVector {
        var raw = [Float](repeating: 0.01, count: SonicFeatureVector.dimension)
        raw[primaryDim % SonicFeatureVector.dimension] = 1.0
        raw[secondaryDim % SonicFeatureVector.dimension] += secondaryWeight
        return SonicFeatureVector(rawValues: raw)
    }

    // MARK: - 1. Sonic Radio Smart Library-Size Fallback & Presets

    func testSonicRadioUsesMetadataFallbackBelow10kTracks() {
        let radio = SonicRadioService()
        var tracks: [Track] = []
        var vectors: [UUID: SonicFeatureVector] = [:]

        let seed = makeTestTrack(title: "Blue in Green", artist: "Miles Davis", album: "Kind of Blue", genre: "Jazz", year: 1959)
        tracks.append(seed)
        vectors[seed.id] = makeVector(primaryDim: 1)

        // 120 tracks (< 10,000 threshold) with complete vectors
        for i in 0..<120 {
            let isJazz = i < 40
            let t = makeTestTrack(
                title: "Track \(i)",
                artist: isJazz ? "Jazz Artist \(i % 15)" : "Metal Artist \(i % 15)",
                album: "Album \(i % 20)",
                genre: isJazz ? "Jazz" : "Heavy Metal",
                year: isJazz ? 1960 + (i % 5) : 2022,
                rating: isJazz ? 90 : 40
            )
            tracks.append(t)
            vectors[t.id] = makeVector(primaryDim: isJazz ? 1 : 10)
        }

        let result = radio.generateQueue(
            preset: .sonicMix,
            seedTrack: seed,
            library: tracks,
            vectorsByTrackID: vectors,
            count: 15,
            randomSeed: 42
        )

        // Must explicitly select metadata mode with `.libraryUnderThreshold`
        if case .metadata(let reason, let analyzed, let total) = result.mode {
            XCTAssertEqual(reason, .libraryUnderThreshold)
            XCTAssertEqual(analyzed, tracks.count)
            XCTAssertEqual(total, tracks.count)
        } else {
            XCTFail("Expected metadata fallback mode for library < 10,000 tracks, got \(result.mode)")
        }
        XCTAssertTrue(result.mode.badgeText.contains("METADATA RADIO"))
        XCTAssertEqual(result.items.count, 15)

        // Metadata affinity should strongly favor Jazz / 1960s tracks over 2022 Metal
        let jazzCount = result.items.filter { $0.track.genres.contains("Jazz") }.count
        XCTAssertGreaterThanOrEqual(jazzCount, 12)
    }

    func testSonicRadioSwitchesToSonicVectorModeAt10kPlusAnalyzedTracks() {
        let radio = SonicRadioService()
        let totalCount = 10_050

        var library: [Track] = []
        library.reserveCapacity(totalCount)
        var vectors: [UUID: SonicFeatureVector] = [:]
        vectors.reserveCapacity(totalCount)

        let seed = makeTestTrack(title: "Ambient Drift", artist: "Brian Eno", album: "Ambient 1", genre: "Ambient", year: 1978)
        library.append(seed)
        let seedVec = makeVector(primaryDim: 3, secondaryDim: 7, secondaryWeight: 0.45)
        vectors[seed.id] = seedVec

        // 30 close sonic neighbors (even with different genres/years to prove vector similarity drives selection!)
        var sonicNeighborIDs = Set<UUID>()
        for i in 0..<30 {
            let t = makeTestTrack(
                title: "Close Sonic \(i)",
                artist: "Sonic Neighbor \(i)",
                album: "Texture \(i)",
                genre: "Classical",
                year: 2018
            )
            library.append(t)
            vectors[t.id] = makeVector(primaryDim: 3, secondaryDim: 7, secondaryWeight: 0.40 + Float(i) * 0.005)
            sonicNeighborIDs.insert(t.id)
        }

        // Remaining 10,019 distant tracks
        for i in 31..<totalCount {
            let t = makeTestTrack(
                title: "Distant \(i)",
                artist: "Distant Artist \(i % 500)",
                album: "Distant Album \(i % 800)",
                genre: "Ambient", // Same genre as seed, but distant sonic vector!
                year: 1978
            )
            library.append(t)
            vectors[t.id] = makeVector(primaryDim: 14 + (i % 8), secondaryDim: 20, secondaryWeight: 0.3)
        }

        let result = radio.generateQueue(
            preset: .sonicMix,
            seedTrack: seed,
            library: library,
            vectorsByTrackID: vectors,
            count: 20,
            randomSeed: 7
        )

        // Must switch cleanly into `.sonic` mode
        if case .sonic(let analyzed, let total) = result.mode {
            XCTAssertEqual(analyzed, totalCount)
            XCTAssertEqual(total, totalCount)
        } else {
            XCTFail("Expected .sonic mode for >= 10,000 analyzed tracks, got \(result.mode)")
        }
        XCTAssertTrue(result.mode.badgeText.contains("SONIC"))
        XCTAssertEqual(result.items.count, 20)

        // Nearly all chosen tracks should come from the true sonic neighborhood
        let matchedNeighbors = result.items.filter { sonicNeighborIDs.contains($0.track.id) }.count
        XCTAssertGreaterThanOrEqual(matchedNeighbors, 18)
        XCTAssertTrue(result.items.allSatisfy { ($0.sonicSimilarity ?? 0) > 0.85 })

        // Verify insufficient-vectors fallback when library >= 10k but vectors < 10k
        let fallbackMode = radio.resolveMode(totalLibraryCount: totalCount, analyzedVectorsCount: 500, preset: .sonicMix, seedHasVector: true)
        if case .metadata(let reason, _, _) = fallbackMode {
            XCTAssertEqual(reason, .insufficientVectors)
        } else {
            XCTFail("Expected .insufficientVectors fallback when < 10k tracks are analyzed")
        }
    }

    func testSonicRadioForgottenFavoritesNeverPlayedAndSimilarArtistsPresets() {
        let radio = SonicRadioService()
        let now = Date(timeIntervalSince1970: 1_796_550_000) // Dec 2026
        let twoYearsAgo = now.addingTimeInterval(-730 * 86400)
        let yesterday = now.addingTimeInterval(-86400)

        let forgotten1 = makeTestTrack(title: "Old Gem 1", artist: "Artist A", album: "Alb A", rating: 100, playCount: 15, lastPlayed: twoYearsAgo, isLoved: true)
        let forgotten2 = makeTestTrack(title: "Old Gem 2", artist: "Artist B", album: "Alb B", rating: 80, playCount: 12, lastPlayed: twoYearsAgo)
        let recentFav = makeTestTrack(title: "Played Yesterday", artist: "Artist C", album: "Alb C", rating: 100, playCount: 25, lastPlayed: yesterday, isLoved: true)
        let neverPlayed1 = makeTestTrack(title: "Unheard 1", artist: "Artist D", album: "Alb D", rating: 0, playCount: 0)
        let neverPlayed2 = makeTestTrack(title: "Unheard 2", artist: "Artist E", album: "Alb E", rating: 0, playCount: 0)

        let library = [forgotten1, forgotten2, recentFav, neverPlayed1, neverPlayed2]

        let forgottenRes = radio.generateQueue(preset: .forgottenFavorites, library: library, count: 10, referenceDate: now, randomSeed: 1)
        XCTAssertEqual(Set(forgottenRes.trackIDs), Set([forgotten1.id, forgotten2.id]))
        XCTAssertFalse(forgottenRes.trackIDs.contains(recentFav.id))

        let unheardRes = radio.generateQueue(preset: .neverPlayed, library: library, count: 10, referenceDate: now, randomSeed: 1)
        XCTAssertEqual(Set(unheardRes.trackIDs), Set([neverPlayed1.id, neverPlayed2.id]))

        let similarRes = radio.generateQueue(preset: .similarArtists, seedTrack: forgotten1, library: library, count: 4, referenceDate: now, randomSeed: 1)
        XCTAssertFalse(similarRes.items.isEmpty)
        XCTAssertFalse(similarRes.trackIDs.contains(forgotten1.id))
    }

    // MARK: - 2. Album Type Classifier & On This Day Anniversaries

    func testAlbumTypeClassifierTagsAndTitleHeuristics() {
        // Explicit release-type tag wins over title
        let taggedLive = makeTestTrack(title: "T1", album: "Mystery Title", customFields: ["RELEASETYPE": ["album;live"]])
        XCTAssertEqual(AlbumTypeClassifier.classify(tracks: [taggedLive]), .live)

        // Heuristics across all 8 AlbumTypes
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Kind of Blue", trackCount: 5, totalDurationSeconds: 2700), .studio)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "MTV Unplugged in New York"), .live)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "In Rainbows (Live at the Basement)"), .live)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Come to Daddy EP"), .ep)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Everything In Its Right Place - Single"), .single)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Home Demos 1995"), .demo)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Greatest Hits", isCompilationFlag: true), .compilation)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Blade Runner (Original Motion Picture Soundtrack)"), .soundtrack)
        XCTAssertEqual(AlbumTypeClassifier.classify(albumTitle: "Further Down the Spiral (Remixes)"), .remix)

        // Present type counts omit zero-count types
        let studioLPTracks = (1...8).map { makeTestTrack(title: "Track \($0)", album: "Studio LP") }
        let counts = AlbumTypeClassifier.presentTypeCounts(for: [
            studioLPTracks,
            [makeTestTrack(title: "2", album: "Live at Red Rocks")]
        ])
        XCTAssertEqual(counts.map(\.type), [.studio, .live])
        XCTAssertEqual(counts.map(\.count), [1, 1])
    }

    func testOnThisDayAnniversariesFormattingAndCapAt8() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))!

        var tracks: [Track] = []
        // Create 12 distinct albums all released on Dec 6 across prior years
        for i in 0..<12 {
            let releaseYear = 2001 - i // i = 0 -> 2001 (25 years ago!)
            tracks.append(makeTestTrack(
                title: "Opening Track \(i)",
                artist: "Artist \(i)",
                album: "Anniversary Album \(i)",
                year: releaseYear,
                releaseDate: String(format: "%04d-12-06", releaseYear),
                playCount: 50 - i,
                artworkHash: "art-\(i)"
            ))
        }
        // Same-year release (0 years ago -> must NOT appear as an anniversary)
        tracks.append(makeTestTrack(title: "Brand New", artist: "New Artist", album: "Today Release", year: 2026, releaseDate: "2026-12-06"))
        // Different day -> must NOT appear
        tracks.append(makeTestTrack(title: "Wrong Day", artist: "Other", album: "Dec 7 Album", year: 2001, releaseDate: "2001-12-07"))

        let anniversaries = OnThisDayCalculator.anniversaries(from: tracks, on: refDate, calendar: cal)

        XCTAssertEqual(anniversaries.count, 8)
        let first2001 = anniversaries.first(where: { $0.releaseYear == 2001 })
        XCTAssertNotNil(first2001)
        XCTAssertEqual(first2001?.yearsAgo, 25)
        XCTAssertEqual(first2001?.caption, "25 years · 6 Dec 2001")
        XCTAssertFalse(anniversaries.contains(where: { $0.releaseYear == 2026 }))
        XCTAssertFalse(anniversaries.contains(where: { $0.releaseDay == 7 }))
    }

    // MARK: - 3. Private Local Year in Review & Shareable Card Renderer

    func testDiscsAreOneAlbumAndCompilationPlaysBelongToTheirArtists() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        func song(_ title: String, artist: String, album: String, albumArtists: [String] = []) -> Track {
            Track(filePath: "/m/\(artist)/\(album)/\(title).flac", dateAdded: utc.date(from: DateComponents(year: 2025, month: 3, day: 1))!,
                  format: .flac, durationSeconds: 200, isLossless: true, title: title, artists: [artist], album: album, albumArtists: albumArtists)
        }
        let first = song("One", artist: "Pink Floyd", album: "The Wall (Disc 1)")
        let second = song("Two", artist: "Pink Floyd", album: "The Wall (Disc 2)")
        let onCompilation = song("Three", artist: "Nina Simone", album: "Jazz Nights", albumArtists: ["Various Artists"])
        let withoutAlbum = song("Four", artist: "Nina Simone", album: "")
        let library = [first, second, onCompilation, withoutAlbum]
        let events = library.enumerated().map { index, track in
            PlayHistoryEntry(
                trackID: track.id, trackTitle: track.title, artistDisplay: track.artistDisplay, album: track.album,
                playedAt: utc.date(from: DateComponents(year: 2026, month: 5, day: 1 + index, hour: 9))!,
                durationPlayedSeconds: 200, completed: true
            )
        }

        let report = YearInReviewService().computeReport(
            year: 2026, playEvents: events, libraryTracks: library, verdictsByTrackID: [:], calendar: utc
        )
        XCTAssertEqual(Set(report.topAlbums.map(\.album)), ["The Wall", "Jazz Nights"])
        XCTAssertEqual(report.topAlbums.first(where: { $0.album == "Jazz Nights" })?.albumArtist, "Various Artists")
        XCTAssertEqual(Set(report.topArtists.map(\.artist)), ["Pink Floyd", "Nina Simone"])
        XCTAssertEqual(report.topArtists.map(\.playCount), [2, 2])
    }

    func testListeningYearsAreGregorianOnEveryDevice() {
        // A Thai iPhone counts Buddhist years by default. Release years and listening years stay Gregorian.
        let calendar = Calendar.gregorianHere
        XCTAssertEqual(calendar.identifier, .gregorian)
        XCTAssertEqual(calendar.timeZone, Calendar.current.timeZone)
        XCTAssertFalse(calendar.monthSymbols[0].hasPrefix("M0"), "Months need names")
        XCTAssertFalse(DateFormatter.dayAndMonth().string(from: Date()).isEmpty)
    }

    func testYearInReviewAccurateStatsAndAll3PNGCardPresets() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!

        let added2026 = cal.date(from: DateComponents(year: 2026, month: 2, day: 10))!

        let hiResTrack = makeTestTrack(
            title: "So What",
            artist: "Miles Davis",
            album: "Kind of Blue",
            format: .flac,
            isLossless: true,
            isHiRes: true,
            dr: 14,
            dateAdded: added2026,
            artworkHash: "hash-kob",
            durationSeconds: 540
        )
        let cdTrack = makeTestTrack(
            title: "Reckoner",
            artist: "Radiohead",
            album: "In Rainbows",
            format: .flac,
            isLossless: true,
            isHiRes: false,
            dr: 8,
            dateAdded: added2026,
            artworkHash: "hash-ir",
            durationSeconds: 290
        )
        let lossyTrack = makeTestTrack(
            title: "Hidden B-Side",
            artist: "Boards of Canada",
            album: "Geogaddi",
            format: .mp3,
            isLossless: false,
            isHiRes: false,
            dr: 10,
            artworkHash: "hash-geo",
            durationSeconds: 240
        )
        // Extra unplayed tracks on Geogaddi so `lossyTrack` qualifies cleanly as a Hidden Gem!
        let geoExtra1 = makeTestTrack(title: "Track 2", artist: "Boards of Canada", album: "Geogaddi")
        let geoExtra2 = makeTestTrack(title: "Track 3", artist: "Boards of Canada", album: "Geogaddi")
        let geoExtra3 = makeTestTrack(title: "Track 4", artist: "Boards of Canada", album: "Geogaddi")

        let library = [hiResTrack, cdTrack, lossyTrack, geoExtra1, geoExtra2, geoExtra3]

        // Build deterministic 2026 play history with:
        // - 5-day consecutive streak (May 29, 30, 31, Jun 1, Jun 2)
        // - Clear peak on Fridays at 22:00 (2026-05-29 is a Friday!)
        // - 1 play in 2025 for YoY delta verification
        var events: [PlayHistoryEntry] = []

        func addPlay(_ track: Track, year: Int, month: Int, day: Int, hour: Int, duration: Double) {
            let d = cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 15))!
            events.append(PlayHistoryEntry(
                trackID: track.id,
                trackTitle: track.title,
                artistDisplay: track.artistDisplay,
                album: track.album,
                playedAt: d,
                durationPlayedSeconds: duration,
                completed: true
            ))
        }

        // Friday May 29, 2026 at 22:00 -> 4 plays (Peak!)
        for _ in 0..<4 {
            addPlay(hiResTrack, year: 2026, month: 5, day: 29, hour: 22, duration: 3600) // 4h
        }
        // Streak days 2..5
        addPlay(hiResTrack, year: 2026, month: 5, day: 30, hour: 14, duration: 3600) // +1h (5h hi-res)
        addPlay(cdTrack, year: 2026, month: 5, day: 31, hour: 15, duration: 3600)    // +1h
        addPlay(cdTrack, year: 2026, month: 6, day: 1, hour: 16, duration: 3600)     // +1h
        addPlay(lossyTrack, year: 2026, month: 6, day: 2, hour: 18, duration: 1800)  // +0.5h
        // Extra plays of lossyTrack so it has >= 2 plays dominating Geogaddi (Hidden Gem)
        addPlay(lossyTrack, year: 2026, month: 7, day: 10, hour: 20, duration: 1800) // +0.5h
        addPlay(lossyTrack, year: 2026, month: 7, day: 11, hour: 20, duration: 7200) // +2h -> total 11h (unlocks!)

        // Previous year (2025) baseline: 5 plays -> 10 plays in 2026 = +100%
        for d in 1...5 {
            addPlay(cdTrack, year: 2025, month: 3, day: d, hour: 12, duration: 300)
        }

        let verdicts: [UUID: SpectralVerdict] = [
            hiResTrack.id: .verifiedHiRes,
            cdTrack.id: .verifiedLossless,
            lossyTrack.id: .lossy
        ]

        let service = YearInReviewService()
        let report = service.computeReport(
            year: 2026,
            playEvents: events,
            libraryTracks: library,
            verdictsByTrackID: verdicts,
            calendar: cal
        )

        // Verify stats accuracy (4 + 1 + 1 + 1 + 0.5 + 0.5 + 2.0 = 10.0 hours -> unlocked!)
        XCTAssertEqual(report.year, 2026)
        XCTAssertEqual(report.totalPlayCount, 10)
        XCTAssertEqual(report.totalListeningHours, 10.0, accuracy: 0.01)
        XCTAssertTrue(report.isUnlocked)
        XCTAssertEqual(report.previousYearPlayCount, 5)
        XCTAssertEqual(report.playCountDeltaPercent ?? 0, 100.0, accuracy: 0.1)
        XCTAssertEqual(report.topArtists.first?.artist, "Miles Davis")
        XCTAssertEqual(report.topAlbums.first?.album, "Kind of Blue")
        XCTAssertEqual(report.longestStreakDays, 5)
        XCTAssertEqual(report.peakSummary, "Peak: Fridays, 22:00")
        XCTAssertEqual(report.peakListeningHeatmap.count, 7)
        XCTAssertEqual(report.peakListeningHeatmap[4][22], 4) // 4 = Friday, hour 22

        // Purity: 5 hiRes + 2 cdTrack = 7/10 lossless (70%), 5/10 verified hi-res (50%), 0% suspect
        XCTAssertEqual(report.purity.losslessPercent, 70.0, accuracy: 0.1)
        XCTAssertEqual(report.purity.trueHiResPercent, 50.0, accuracy: 0.1)
        XCTAssertEqual(report.purity.suspectPercent, 0.0, accuracy: 0.1)

        // Play-weighted DR14: (5*14 + 2*8 + 3*10) / 10 = 116 / 10 = 11.6
        XCTAssertEqual(report.averageDR14 ?? 0, 11.6, accuracy: 0.05)

        // Hidden Gems includes `lossyTrack` ("Hidden B-Side")
        XCTAssertTrue(report.hiddenGems.contains(where: { $0.trackID == lossyTrack.id }))

        // Render and verify valid non-empty PNGs for all 3 card sizes with real album artwork compositing!
        let artworkMap: [String: Data] = [
            "hash-kob": makeSolidPNGArtwork(r: 0.15, g: 0.35, b: 0.65),
            "hash-ir": makeSolidPNGArtwork(r: 0.85, g: 0.32, b: 0.14),
            "hash-geo": makeSolidPNGArtwork(r: 0.25, g: 0.55, b: 0.35)
        ]

        let expectedDimensions: [(YearInReviewCardPreset, Int, Int)] = [
            (.story1080x1920, 1080, 1920),
            (.square1200x1200, 1200, 1200),
            (.wide1600x900, 1600, 900)
        ]

        for (preset, expW, expH) in expectedDimensions {
            let options = YearInReviewCardOptions(preset: preset, theme: .braunPaper, hideTrackTitles: false)
            let pngData = try XCTUnwrap(YearInReviewCardRenderer.renderPNGData(
                report: report,
                options: options,
                artworkDataByHash: artworkMap
            ))

            XCTAssertGreaterThan(pngData.count, 10_000, "PNG should be substantial for \(preset)")
            // Valid PNG magic header
            XCTAssertEqual(Array(pngData.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            // Decode back via ImageIO to verify exact dimensions & embedded description metadata
            let source = try XCTUnwrap(CGImageSourceCreateWithData(pngData as CFData, nil))
            let decodedImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decodedImg.width, expW)
            XCTAssertEqual(decodedImg.height, expH)

            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let pngDict = props?[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            let desc = pngDict?[kCGImagePropertyPNGDescription] as? String
            XCTAssertNotNil(desc)
            XCTAssertTrue(desc?.contains("2026") == true)
        }

        // Also verify Graphite theme + hideTrackTitles privacy toggle renders cleanly
        let privateGraphite = YearInReviewCardRenderer.renderPNGData(
            report: report,
            options: YearInReviewCardOptions(preset: .square1200x1200, theme: .braunGraphite, hideTrackTitles: true),
            artworkDataByHash: artworkMap
        )
        XCTAssertNotNil(privateGraphite)
    }
}
