import XCTest
@testable import SonoKeepCore

final class NeonAlbumGrouperTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        id: UUID = UUID(),
        path: String = "/Music/Artist/Album/track.flac",
        title: String = "Track",
        artists: [String] = [],
        album: String = "",
        albumArtists: [String] = [],
        genres: [String] = [],
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        year: Int? = nil,
        duration: Double = 210,
        format: AudioFormat = .flac,
        sampleRate: Int = 44_100,
        bitDepth: Int = 16,
        isLossless: Bool = true,
        artworkHash: String? = nil,
        isCompilation: Bool = false,
        work: String? = nil,
        movement: String? = nil,
        customFields: [String: [String]] = [:],
        albumType: String? = nil
    ) -> Track {
        Track(
            id: id,
            filePath: path,
            format: format,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            durationSeconds: duration,
            isLossless: isLossless,
            artworkHash: artworkHash,
            title: title,
            artists: artists,
            album: album,
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: trackNumber,
            trackTotal: trackTotal,
            discNumber: discNumber,
            discTotal: discTotal,
            year: year,
            isCompilation: isCompilation,
            work: work,
            movement: movement,
            customFields: customFields,
            albumType: albumType
        )
    }

    // MARK: - Empty Input

    func testEmptyInputReturnsEmpty() {
        XCTAssertTrue(AlbumGrouper.group(tracks: []).isEmpty)
        XCTAssertTrue(AlbumGrouper.groupByReleaseType(tracks: []).isEmpty)
    }

    // MARK: - Multi-Disc Suffix Stripping & Inferred Disc Sorting

    func testMultiDiscSuffixesUnifyAndSortByInferredAndExplicitDisc() {
        let tD2T6 = makeTrack(
            path: "/m/wall/d2t6.flac",
            title: "Comfortably Numb",
            artists: ["Pink Floyd"],
            album: "The Wall [CD 2]",
            albumArtists: ["Pink Floyd"],
            trackNumber: 6,
            discNumber: nil,
            discTotal: 2,
            year: 1979
        )
        let tD1T5 = makeTrack(
            path: "/m/wall/d1t5.flac",
            title: "Another Brick",
            artists: ["Pink Floyd feat. Children Choir"],
            album: "  the   wall  (disc 1) ",
            albumArtists: ["  pink floyd "],
            trackNumber: 5,
            discNumber: nil,
            discTotal: 2,
            year: 1979
        )
        let tD1T1 = makeTrack(
            path: "/m/wall/d1t1.flac",
            title: "In the Flesh?",
            artists: ["Pink Floyd"],
            album: "The Wall (Disc 1)",
            albumArtists: ["Pink Floyd"],
            trackNumber: 1,
            discNumber: 1,
            discTotal: 2,
            year: 1980
        )
        let tD2T1 = makeTrack(
            path: "/m/wall/d2t1.flac",
            title: "Hey You",
            artists: ["Pink Floyd"],
            album: "The Wall, Disc 2 of 2",
            albumArtists: ["Pink Floyd"],
            trackNumber: 1,
            discNumber: nil,
            year: 1979
        )
        // Explicit discNumber > 0 takes precedence over suffix
        let tExplicitDisc3 = makeTrack(
            path: "/m/wall/d3t1.flac",
            title: "Bonus Live",
            artists: ["Pink Floyd"],
            album: "The Wall (Disc 2)",
            albumArtists: ["Pink Floyd"],
            trackNumber: 1,
            discNumber: 3,
            year: 1979
        )

        let grouped = AlbumGrouper.group(tracks: [tD2T6, tExplicitDisc3, tD1T5, tD1T1, tD2T1])
        XCTAssertEqual(grouped.count, 1)

        let wall = grouped[0]
        XCTAssertEqual(wall.id, "pink floyd|the wall")
        XCTAssertEqual(wall.title, "The Wall")
        XCTAssertEqual(wall.albumArtist, "Pink Floyd")
        XCTAssertEqual(wall.discCount, 3)
        XCTAssertEqual(wall.trackCount, 5)
        XCTAssertEqual(wall.year, 1979)
        XCTAssertEqual(wall.releaseType, .album)
        XCTAssertEqual(wall.trackIDs, [tD1T1.id, tD1T5.id, tD2T1.id, tD2T6.id, tExplicitDisc3.id])
    }

    func testStripDiscSuffixPreservesDeluxeYearAndNumericTitles() {
        let nonDiscTitles = [
            "1989 (Deluxe)",
            "OK Computer (Remastered 2017)",
            "Symphony No. 9",
            "Album Volume 42",
            "Area 51",
            "ABCD 2"
        ]
        for title in nonDiscTitles {
            let stripped = AlbumGrouper.stripDiscSuffix(from: title)
            XCTAssertEqual(stripped.baseTitle, title, title)
            XCTAssertNil(stripped.inferredDisc, title)
        }
        // Unicode title with disc suffix still strips cleanly
        let uni = AlbumGrouper.stripDiscSuffix(from: "Café Tacvba (Disc 2)")
        XCTAssertEqual(uni.baseTitle, "Café Tacvba")
        XCTAssertEqual(uni.inferredDisc, 2)
    }

    // MARK: - Compilations & Folder-Sibling Isolation

    func testCompilationsPullUnmarkedSameFolderSiblingOnly() {
        let compMarked = makeTrack(
            path: "/m/now/1.flac",
            title: "Hit One",
            artists: ["Artist A"],
            album: "Greatest Hits",
            trackNumber: 1,
            year: 2005,
            isCompilation: true
        )
        let compUnmarkedSameFolder = makeTrack(
            path: "/m/now/2.flac",
            title: "Hit Two",
            artists: ["Artist B"],
            album: "Greatest Hits",
            trackNumber: 2,
            year: 2005,
            isCompilation: false
        )
        // Explicit albumArtist in the SAME folder must NOT be pulled into Various Artists
        let explicitInSameFolder = makeTrack(
            path: "/m/now/3.flac",
            title: "Solo Cut",
            artists: ["Soloist"],
            album: "Greatest Hits",
            albumArtists: ["Soloist"],
            trackNumber: 1,
            year: 2005
        )
        // Unmarked track in a DIFFERENT folder with the same album title stays with its own artist
        let abba = makeTrack(
            path: "/m/abba/1.flac",
            title: "Dancing Queen",
            artists: ["ABBA"],
            album: "Greatest Hits",
            trackNumber: 1,
            year: 1976
        )

        let grouped = AlbumGrouper.group(tracks: [abba, compUnmarkedSameFolder, explicitInSameFolder, compMarked])
        XCTAssertEqual(grouped.count, 3)

        let byArtist = Dictionary(uniqueKeysWithValues: grouped.map { ($0.albumArtist, $0) })
        XCTAssertEqual(byArtist["Various Artists"]?.trackIDs, [compMarked.id, compUnmarkedSameFolder.id])
        XCTAssertEqual(byArtist["Various Artists"]?.releaseType, .compilation)
        XCTAssertEqual(byArtist["Various Artists"]?.isCompilation, true)

        XCTAssertEqual(byArtist["Soloist"]?.trackIDs, [explicitInSameFolder.id])
        XCTAssertEqual(byArtist["ABBA"]?.trackIDs, [abba.id])
        XCTAssertEqual(byArtist["ABBA"]?.releaseType, .compilation) // title cue "Greatest Hits"
    }

    func testVariousArtistsAliasesUnify() {
        let t1 = makeTrack(path: "/m/va/1.flac", title: "A", artists: ["One"], album: "Club Mix", albumArtists: ["VA"], trackNumber: 1)
        let t2 = makeTrack(path: "/m/va/2.flac", title: "B", artists: ["Two"], album: "club mix", albumArtists: ["V.A."], trackNumber: 2)
        let t3 = makeTrack(path: "/m/va/3.flac", title: "C", artists: ["Three"], album: "Club Mix", albumArtists: ["V/A"], trackNumber: 3)
        let t4 = makeTrack(path: "/m/va/4.flac", title: "D", artists: ["Four"], album: "Club Mix", albumArtists: ["Various"], trackNumber: 4)

        let grouped = AlbumGrouper.group(tracks: [t4, t2, t1, t3])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].id, "various artists|club mix")
        XCTAssertEqual(grouped[0].albumArtist, "Various Artists")
        XCTAssertEqual(grouped[0].releaseType, .compilation)
        XCTAssertEqual(grouped[0].trackIDs, [t1.id, t2.id, t3.id, t4.id])
    }

    // MARK: - Album Artist Resolution & Display Tie-Breaking

    func testDisplayTitleAndArtistTieBreakingPrefersMajorityThenCapitalizedThenLocalizedStandard() {
        // Equal frequency: capitalized beats all-lowercase
        let tLower = makeTrack(path: "/m/c/1.flac", title: "Track 1", artists: ["the strokes"], album: "is this it", albumArtists: ["the strokes"], trackNumber: 1, year: 2001)
        let tTitle = makeTrack(path: "/m/c/2.flac", title: "Track 2", artists: ["The Strokes"], album: "Is This It", albumArtists: ["The Strokes"], trackNumber: 2, year: 2001)

        let grouped = AlbumGrouper.group(tracks: [tLower, tTitle])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].title, "Is This It")
        XCTAssertEqual(grouped[0].albumArtist, "The Strokes")

        // Majority wins over capitalized minority
        let tLower2 = makeTrack(path: "/m/c/3.flac", title: "Track 3", artists: ["the strokes"], album: "is this it", albumArtists: ["the strokes"], trackNumber: 3, year: 2001)
        let groupedMajority = AlbumGrouper.group(tracks: [tLower, tTitle, tLower2])
        XCTAssertEqual(groupedMajority.count, 1)
        XCTAssertEqual(groupedMajority[0].title, "is this it")
        XCTAssertEqual(groupedMajority[0].albumArtist, "the strokes")
    }

    func testGuestArtistStrippingAndMultiArtistJoining() {
        let t1 = makeTrack(path: "/m/g/1.flac", title: "One", artists: ["Kanye West"], album: "Graduation", trackNumber: 1)
        let t2 = makeTrack(path: "/m/g/2.flac", title: "Two", artists: ["Kanye West feat. T-Pain"], album: "Graduation", trackNumber: 2)
        let t3 = makeTrack(path: "/m/g/3.flac", title: "Three", artists: ["Kanye West (ft. Mos Def)"], album: "Graduation", trackNumber: 3)
        let multi = makeTrack(path: "/m/m/1.flac", title: "Collab", artists: ["  Daft Punk ", "", "Pharrell"], album: "Single Cut", albumArtists: ["Daft Punk", "  Pharrell  "], trackNumber: 1)

        let grouped = AlbumGrouper.group(tracks: [t3, multi, t1, t2])
        XCTAssertEqual(grouped.count, 2)
        let grad = grouped.first { $0.title == "Graduation" }
        XCTAssertEqual(grad?.albumArtist, "Kanye West")
        XCTAssertEqual(grad?.trackIDs, [t1.id, t2.id, t3.id])

        let collab = grouped.first { $0.title == "Single Cut" }
        XCTAssertEqual(collab?.albumArtist, "Daft Punk; Pharrell")
    }

    func testEmptyAndWhitespaceAlbumAndArtistFallbackToUnknown() {
        let t1 = makeTrack(path: "/m/u/1.mp3", title: "B", artists: [], album: "", albumArtists: [], format: .mp3, isLossless: false)
        let t2 = makeTrack(path: "/m/u/2.mp3", title: "A", artists: ["   "], album: "  \t ", albumArtists: [" "], format: .mp3, isLossless: false)

        let grouped = AlbumGrouper.group(tracks: [t1, t2])
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].id, "unknown artist|unknown album")
        XCTAssertEqual(grouped[0].title, "Unknown Album")
        XCTAssertEqual(grouped[0].albumArtist, "Unknown Artist")
        XCTAssertEqual(grouped[0].isLossless, false)
        XCTAssertEqual(grouped[0].trackIDs, [t2.id, t1.id]) // sorted by displayTitle when trackNumber is nil
    }

    // MARK: - Classical Works & Release Type Classification

    func testClassicalWorkAndMovementsClassifyAsAlbumEvenWhenShort() {
        let movements = (1...3).map { (i: Int) in
            makeTrack(
                path: "/m/sonata/\(i).flac",
                title: "Movement \(i)",
                artists: ["Alfred Brendel"],
                album: "Moonlight Sonata",
                albumArtists: ["Alfred Brendel"],
                trackNumber: i,
                year: 1995,
                duration: 180,
                work: "Piano Sonata No. 14",
                movement: "Mvt \(i)"
            )
        }
        let plainShort = (1...3).map { (i: Int) in
            makeTrack(
                path: "/m/short/\(i).flac",
                title: "Short \(i)",
                artists: ["Alfred Brendel"],
                album: "Short Pieces",
                albumArtists: ["Alfred Brendel"],
                trackNumber: i,
                year: 1996,
                duration: 180
            )
        }

        let grouped = AlbumGrouper.group(tracks: movements + plainShort)
        XCTAssertEqual(grouped.count, 2)
        XCTAssertEqual(grouped.first { $0.title == "Moonlight Sonata" }?.releaseType, .album)
        XCTAssertEqual(grouped.first { $0.title == "Short Pieces" }?.releaseType, .single)
    }

    func testExplicitTagsAndTitleCuesReleaseClassification() {
        let customEP = makeTrack(
            path: "/m/r/1.flac", title: "A", artists: ["Boards of Canada"], album: "Twoism",
            albumArtists: ["Boards of Canada"], trackNumber: 1, duration: 300,
            customFields: ["MusicBrainz Album Type": ["ep"]]
        )
        let tagSingle = makeTrack(
            path: "/m/r/2.flac", title: "B", artists: ["Aphex Twin"], album: "Windowlicker",
            albumArtists: ["Aphex Twin"], trackNumber: 1, duration: 1_500, albumType: "single"
        )
        let tagAlbum = makeTrack(
            path: "/m/r/3.flac", title: "C", artists: ["Sleep"], album: "Dopesmoker",
            albumArtists: ["Sleep"], trackNumber: 1, duration: 300, albumType: "studio"
        )
        let titleSingle = makeTrack(
            path: "/m/r/4.flac", title: "D", artists: ["M83"], album: "Midnight City (Single)",
            albumArtists: ["M83"], trackNumber: 1, duration: 240
        )
        let titleEP = makeTrack(
            path: "/m/r/5.flac", title: "E", artists: ["Burial"], album: "Kindred (EP)",
            albumArtists: ["Burial"], trackNumber: 1, duration: 2_400
        )

        let byType = AlbumGrouper.groupByReleaseType(tracks: [customEP, tagSingle, tagAlbum, titleSingle, titleEP])
        XCTAssertEqual(byType[.ep]?.map(\.title).sorted(), ["Kindred (EP)", "Twoism"])
        XCTAssertEqual(byType[.single]?.map(\.title).sorted(), ["Midnight City (Single)", "Windowlicker"])
        XCTAssertEqual(byType[.album]?.map(\.title), ["Dopesmoker"])
    }

    // MARK: - Unicode, Numeric Sort Parity, Tie-Breaking & Metadata Aggregation

    func testUnicodeNFCNFDUnificationAndLocalizedStandardOrderWithTieBreakers() {
        let nfdCafe = "Cafe\u{0301} Tacvba"
        let nfcCafe = "Caf\u{00E9} Tacvba"
        let c1 = makeTrack(path: "/m/u/c1.flac", title: "Ingrata", artists: [nfdCafe], album: "Re", albumArtists: [nfdCafe], trackNumber: 1, year: 1994)
        let c2 = makeTrack(path: "/m/u/c2.flac", title: "Las Flores", artists: [nfcCafe], album: "Re", albumArtists: [nfcCafe], trackNumber: 2, year: 1994)

        let lowUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let highUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let s10 = makeTrack(path: "/m/u/s10.flac", title: "Track 10", artists: ["Sigur Rós"], album: "Album 10", albumArtists: ["Sigur Rós"], trackNumber: nil, year: 2002)
        let s2High = makeTrack(id: highUUID, path: "/m/u/s2b.flac", title: "Track 2", artists: ["Sigur Rós"], album: "Album 10", albumArtists: ["Sigur Rós"], trackNumber: nil, year: 2002)
        let s2Low = makeTrack(id: lowUUID, path: "/m/u/s2a.flac", title: "Track 2", artists: ["Sigur Rós"], album: "Album 10", albumArtists: ["Sigur Rós"], trackNumber: nil, year: 2002)
        let sAlbum2 = makeTrack(path: "/m/u/sa2.flac", title: "First", artists: ["Sigur Rós"], album: "Album 2", albumArtists: ["Sigur Rós"], trackNumber: 1, year: 2002)
        let bjork = makeTrack(path: "/m/u/b1.flac", title: "Army of Me", artists: ["Björk"], album: "Post", albumArtists: ["Björk"], trackNumber: 1, year: 1995)

        let grouped = AlbumGrouper.group(tracks: [s10, s2High, c2, bjork, sAlbum2, s2Low, c1])
        XCTAssertEqual(grouped.count, 4)

        // Verify NFC/NFD unified
        let cafe = grouped.first { $0.title == "Re" }
        XCTAssertEqual(cafe?.trackIDs, [c1.id, c2.id])

        // Verify numeric album sorting: "Album 2" precedes "Album 10" for same artist & year
        let sigurAlbums = grouped.filter { $0.albumArtist == "Sigur Rós" }
        XCTAssertEqual(sigurAlbums.map(\.title), ["Album 2", "Album 10"])

        // Verify numeric track title sort + UUID tie-breaking inside "Album 10"
        XCTAssertEqual(sigurAlbums[1].trackIDs, [lowUUID, highUUID, s10.id])

        // Verify overall album order matches localizedStandardCompare(artist, year, title)
        let expectedOrder = grouped.sorted { lhs, rhs in
            let artistCmp = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
            if artistCmp != .orderedSame { return artistCmp == .orderedAscending }
            let y1 = lhs.year ?? Int.max
            let y2 = rhs.year ?? Int.max
            if y1 != y2 { return y1 < y2 }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        XCTAssertEqual(grouped.map(\.id), expectedOrder.map(\.id))
    }

    func testGenreDeduplicationAndMetadataAggregation() {
        let t1 = makeTrack(
            path: "/m/g/1.flac", title: "One", artists: ["Artist"], album: "Meta", albumArtists: ["Artist"],
            genres: ["Progressive Rock", "Rock", ""], trackNumber: 1, year: 1982, duration: 120,
            sampleRate: 44_100, bitDepth: 16, isLossless: true, artworkHash: ""
        )
        let t2 = makeTrack(
            path: "/m/g/2.flac", title: "Two", artists: ["Artist"], album: "Meta", albumArtists: ["Artist"],
            genres: ["progressive rock", "  Art   Rock "], trackNumber: 2, year: 1980, duration: 180,
            sampleRate: 96_000, bitDepth: 24, isLossless: true, artworkHash: "hash-2"
        )
        let t3 = makeTrack(
            path: "/m/g/3.mp3", title: "Three", artists: ["Artist"], album: "Meta", albumArtists: ["Artist"],
            genres: ["ROCK", "Ambient"], trackNumber: 3, year: 0, duration: 200,
            format: .mp3, sampleRate: 44_100, bitDepth: 16, isLossless: false, artworkHash: "hash-3"
        )

        let grouped = AlbumGrouper.group(tracks: [t3, t1, t2])
        XCTAssertEqual(grouped.count, 1)
        let album = grouped[0]
        XCTAssertEqual(album.year, 1980)
        XCTAssertEqual(album.totalDurationSeconds, 500, accuracy: 0.001)
        XCTAssertEqual(album.artworkHash, "hash-2")
        XCTAssertEqual(album.isLossless, false)
        XCTAssertEqual(album.isHiRes, true)
        XCTAssertEqual(album.genres, ["Progressive Rock", "Rock", "Art Rock", "Ambient"])
    }

    func testNormalizeGroupingTokenMatchesFoundationReference() {
        // Every printable ASCII character
        for code in UInt8(0x20)..<UInt8(0x7F) {
            let s = String(UnicodeScalar(code))
            let expected = s.precomposedStringWithCanonicalMapping
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .lowercased()
            XCTAssertEqual(AlbumGrouper.normalizeGroupingToken(s), expected, "ASCII \(code)")
        }

        let samples = [
            "", "   ", "Pink Floyd", "pink floyd", "  Pink   Floyd \n\t ",
            "Cafe\u{0301}  Tacvba", "Caf\u{00E9} Tacvba", "BJÖRK", "AC/DC", "R.E.M."
        ]
        for sample in samples {
            let expected = sample.precomposedStringWithCanonicalMapping
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .lowercased()
            XCTAssertEqual(AlbumGrouper.normalizeGroupingToken(sample), expected, sample)
        }
    }
}
