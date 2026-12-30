import SQLite3
import XCTest
@testable import SonoKeepCore

/// Which album a song is filed under. The Mac's album page has one way for small libraries and one for large ones,
/// and the iPhone has its own, so every case goes through all three.
final class AlbumFilingTests: XCTestCase {
    func testGuestsAreTakenOffTheArtist() {
        let expected = [
            "Kanye West feat. T-Pain": "Kanye West", "Kanye West ft. T-Pain": "Kanye West", "Kanye West Feat T-Pain": "Kanye West",
            "Kanye West (feat. T-Pain)": "Kanye West", "Kanye West [ft T-Pain]": "Kanye West", "Kanye West featuring T-Pain": "Kanye West",
            "DECO*27 feat.初音ミク": "DECO*27", "Beyoncé, FEAT. Jay-Z": "Beyoncé",
            // The same letters, but no guests
            "Little Feat": "Little Feat", "Little Feat & Friends": "Little Feat & Friends", "Little Feat and Friends": "Little Feat and Friends",
            "Ft. Worth Symphony": "Ft. Worth Symphony", "Birds of a Feather": "Birds of a Feather", "Pink Floyd": "Pink Floyd",
            "Fleet Foxes": "Fleet Foxes", "Daft Punk": "Daft Punk", "The Features Band": "The Features Band", "feat. Nobody": "feat. Nobody", "": ""
        ]
        for (artist, lead) in expected { XCTAssertEqual(AlbumGrouper.withoutGuests(artist), lead) }
    }

    func testDiscNumbersNeedAWordOfTheirOwn() {
        let expected: [String: (String, Int?)] = [
            "The Wall (Disc 1)": ("The Wall", 1), "The Wall CD2": ("The Wall", 2), "The Wall, Disc 2 of 2": ("The Wall", 2),
            "The Wall [CD 2]": ("The Wall", 2), "ABCD 2": ("ABCD 2", nil), "Area 51": ("Area 51", nil), "1989 (Deluxe)": ("1989 (Deluxe)", nil)
        ]
        for (title, (base, disc)) in expected {
            let result = AlbumGrouper.stripDiscSuffix(from: title)
            XCTAssertEqual(result.baseTitle, base)
            XCTAssertEqual(result.inferredDisc, disc, title)
        }
    }

    func testAGuestDoesNotMakeAnAlbumOfItsOwn() async throws {
        try await expectAlbums(["Kanye West|Graduation|3"], from: [
            song("1", "Kanye West", "Graduation"),
            song("2", "Kanye West feat. T-Pain", "Graduation"),
            song("3", "Kanye West (ft. Mos Def)", "Graduation")
        ])
    }

    func testGreatestHitsStayWithTheirArtistEvenWhenMarkedAsCompilation() async throws {
        try await expectAlbums(["ABBA|Greatest Hits|1", "Queen|Greatest Hits|2"], from: [
            song("1", "Queen", "Greatest Hits", albumArtist: "Queen", compilation: true),
            song("2", "Queen feat. David Bowie", "Greatest Hits", albumArtist: "Queen", compilation: true),
            song("3", "ABBA", "Greatest Hits", albumArtist: "ABBA", compilation: true)
        ])
    }

    func testCompilationsWithoutAnAlbumArtistBelongToVariousArtists() async throws {
        let songs = [
            song("1", "Artist One", "Now 50", compilation: true), song("2", "Artist Two", "Now 50", compilation: true),
            song("3", "Artist Three", "Now 51", albumArtist: "Various Artists")
        ]
        try await expectAlbums(["Various Artists|Now 50|2", "Various Artists|Now 51|1"], from: songs)
    }

    func testAnUnmarkedSongFollowsTheCompilationInItsFolderOnly() {
        let songs = [
            song("now/1", "Artist One", "Greatest Hits", compilation: true), song("now/2", "Artist Two", "Greatest Hits"),
            song("abba/1", "ABBA", "Greatest Hits"), song("abba/2", "ABBA", "Greatest Hits")
        ]
        let albums = AlbumGrouper.group(tracks: songs).map { "\($0.albumArtist)|\($0.trackCount)" }
        XCTAssertEqual(albums.sorted(), ["ABBA|2", "Various Artists|2"])
    }

    func testShortenedAndMissingNamesFindTheirSongs() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let short = song("1", "Artist One", "Mix", albumArtist: "VA")
        let nameless = song("2", "", "Demo")
        try await db.upsertTracks([short, nameless])
        for track in [short, nameless] {
            let found = try await db.fetchTracksForAlbum(album: track.album, albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track))
            XCTAssertEqual(found.map(\.id), [track.id])
        }
    }

    func testAnOlderLibraryIsRefiledOnce() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sk-filing-\(UUID().uuidString)/library.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var own = song("4", "Queen", "Live", albumArtist: "Queen")
        own.sortAlbumArtist = "Queen, The"
        var sorted = song("3", "Prince ft. Eve", "Rave")
        sorted.sortAlbumArtist = "Mine"
        let songs = [song("1", "Kanye West", "Graduation"), song("2", "Kanye West feat. T-Pain", "Graduation"), sorted, own,
                     song("5", "Artist One", "Now 50", compilation: true)]
        do {
            let db = try LibraryDatabase(url: url)
            var hiRes = songs[0]
            hiRes.sampleRate = 96_000
            try await db.upsertTracks([hiRes] + songs.dropFirst())
            for track in songs.prefix(2) {
                try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: track.id, vector: Data([1, 2, 3])))
            }
            await db.close()
        }
        // What version 7 had written for the same songs
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        sqlite3_create_collation_v2(raw, "MAC_LOCALIZED", SQLITE_UTF8, nil, { _, leftCount, left, rightCount, right in
            let order = memcmp(left!, right!, Int(min(leftCount, rightCount)))
            return order != 0 ? order : leftCount - rightCount
        }, nil)
        XCTAssertEqual(sqlite3_exec(raw, """
            UPDATE tracks SET album_artist_display = artist_display WHERE album_artists_json = '[]';
            UPDATE tracks SET effective_sort_album_artist = album_artist_display WHERE COALESCE(sort_album_artist, '') = '';
            DELETE FROM schema_version WHERE version = 8;
            INSERT OR IGNORE INTO schema_version(version, applied_at) VALUES (7, 0);
            UPDATE library_stats_totals SET total_albums = 5;
            REINDEX;
            """, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(raw)))
        sqlite3_close(raw)

        let db = try LibraryDatabase(url: url)
        let albums = try await db.fetchAlbumSummaries(sort: .albumTitle).map { "\($0.albumArtist)|\($0.album)|\($0.trackCount)" }
        XCTAssertEqual(albums, ["Kanye West|Graduation|2", "Queen|Live|1", "Various Artists|Now 50|1", "Prince|Rave|1"])
        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.totalAlbums, 4)
        let order = try await db.fetchOrderedTrackIDs(sort: TrackSortSpec(field: "albumArtist", ascending: true))
        XCTAssertEqual(order.compactMap { id in songs.first { $0.id == id }?.filePath }, ["1", "2", "3", "4", "5"].map { "/Music/\($0).flac" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: LibraryDatabase.preMigrationBackupURL(for: url, targetVersion: 8).path))
        // The sound of the 96 kHz file was measured on another scale. It is analyzed again.
        let analyzed = try await db.fetchAllSonicFeatures()
        XCTAssertEqual(Array(analyzed.keys), [songs[1].id])
    }

    /// Three movements in twelve minutes are a sonata, not an EP.
    func testAWorkInMovementsIsAnAlbumHoweverShort() {
        let plain = (1...4).map { song("\($0)", "Alfred Brendel", "Sonata") }
        XCTAssertEqual(AlbumGrouper.classifyReleaseType(for: plain), .ep)
        let sonata = plain.map { track in
            var track = track
            track.work = "Piano Sonata No. 14"
            track.movement = "Movement \(track.title)"
            return track
        }
        XCTAssertEqual(AlbumGrouper.classifyReleaseType(for: sonata), .album)
        XCTAssertEqual(AlbumGrouper.classifyReleaseType(for: Array(sonata.prefix(3))), .album)
        XCTAssertEqual(AlbumGrouper.classifyReleaseType(for: Array(sonata.prefix(1))), .single)
    }

    /// "é" can be one sign or two, and SQLite knows the capitals of A to Z only. In a large library such an album stood there
    /// twice, both cards opened the songs of the same half, and playing it left the other half out.
    func testAnAlbumWrittenInTwoWaysIsOneAlbum() async throws {
        let one = "\u{C1}g\u{E6}tis byrjun", two = "A\u{301}g\u{E6}tis byrjun"
        try await expectAlbums(["Sigur R\u{F3}s|\(one)|4"], from: [
            song("1", "Sigur R\u{F3}s", one), song("2", "Sigur R\u{F3}s", two), song("3", "Sigur Ro\u{301}s", one), song("4", "Sigur Ro\u{301}s", two),
        ])

        var songs = [song("1", "Bj\u{F6}rk", "\u{C9}t\u{C9}"), song("2", "BJ\u{D6}RK", "\u{E9}t\u{E9}"), song("3", "Bjork", "ete")]
        songs[0].year = 1990
        songs[1].year = 1985
        songs[1].artworkHash = "cover"
        songs[1].sampleRate = 96_000
        songs[1].isLossless = true
        songs[1].dateAdded = Date(timeIntervalSince1970: 2_000_000_000)
        let db = try LibraryDatabase(inMemory: true)
        try await db.upsertTracks(songs)
        for sort in AlbumSortOrder.allCases {
            let rows = try await db.fetchAlbumSummaries(sort: sort)
            XCTAssertEqual(rows.map(\.trackCount).sorted(), [1, 2], sort.rawValue)
            XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "Two cards with one identity")
            let row = try XCTUnwrap(rows.first { $0.trackCount == 2 })
            XCTAssertEqual(row.year, 1985)
            XCTAssertEqual(row.artworkHash, "cover")
            XCTAssertTrue(row.isHiRes)
            XCTAssertEqual(row.totalDuration, 400)
            XCTAssertEqual(row.dateAdded, songs[1].dateAdded)
            let found = try await db.fetchTracksForAlbum(album: row.album, albumArtist: row.albumArtist)
            XCTAssertEqual(found.map(\.title), ["1", "2"])
        }
        // Page by page, with such albums before, on and after each page.
        try await db.upsertTracks((0..<60).map { n in
            var song = song("p\(n)", ["\u{C9}mile", "\u{E9}mile", "E\u{301}mile", "Zoe"][n % 4], "Album \(n % 7)")
            song.year = n % 5 == 0 ? nil : 1970 + n * 7 % 40
            song.dateAdded = Date(timeIntervalSince1970: 1_700_000_000 + Double(n * 37 % 60))
            return song
        })
        for sort in AlbumSortOrder.allCases {
            let all = try await db.fetchAlbumSummaries(sort: sort)
            XCTAssertEqual(all.map(\.trackCount).reduce(0, +), 63)
            XCTAssertEqual(all.count, 16)
            for size in [1, 3, 5, 16, 20] {
                var pages: [AlbumSummaryRow] = []
                for offset in stride(from: 0, through: 20, by: size) {
                    pages += try await db.fetchAlbumSummaries(sort: sort, limit: size, offset: offset)
                }
                XCTAssertEqual(pages, all, "\(sort) in pages of \(size)")
            }
            // Six songs written one way and six the other are twelve, and stand where twelve belong.
            switch sort {
            case .trackCount: XCTAssertEqual(all.map(\.trackCount), all.map(\.trackCount).sorted(by: >))
            case .duration: XCTAssertEqual(all.map(\.totalDuration), all.map(\.totalDuration).sorted(by: >))
            case .yearNewest: XCTAssertEqual(all.map { $0.year ?? 0 }, all.map { $0.year ?? 0 }.sorted(by: >))
            case .yearOldest: XCTAssertEqual(all.map { $0.year ?? 9_999 }, all.map { $0.year ?? 9_999 }.sorted())
            case .dateAddedNewest: XCTAssertEqual(all.map(\.dateAdded), all.map(\.dateAdded).sorted(by: >))
            case .dateAddedOldest: XCTAssertEqual(all.map(\.dateAdded), all.map(\.dateAdded).sorted())
            default: break
            }
            let rest = try await db.fetchAlbumSummaries(sort: sort, offset: 10)
            XCTAssertEqual(rest, Array(all.dropFirst(10)))
        }
        let plain = try await db.fetchTracksForAlbum(album: "ETE", albumArtist: "bjork")
        XCTAssertEqual(plain.map(\.title), ["3"], "Letters without accents are other letters")
        await db.close()
    }

    /// The number of albums stayed too high for good once an album had been saved in two spellings, one after the other.
    func testTheNumberOfAlbumsDoesNotDependOnTheSpelling() async throws {
        let db = try LibraryDatabase(inMemory: true)
        var songs = [song("1", "Bj\u{F6}rk", "Jo\u{301}ga"), song("2", "Bjo\u{308}rk", "J\u{F3}ga"), song("3", "BJ\u{D6}RK", "J\u{D3}GA")]
        for index in songs.indices {
            songs[index].genres = [["\u{C9}lectro"], ["E\u{301}lectro"], ["e\u{301}lectro"]][index]
            try await db.upsertTracks([songs[index]])
            let stats = try await db.fetchLibraryStats()
            XCTAssertEqual([stats.totalTracks, stats.totalAlbums, stats.totalArtists, stats.totalGenres], [index + 1, 1, 1, 1])
        }
        let counted = try await db.rebuildLibraryStats()
        XCTAssertEqual([counted.totalAlbums, counted.totalArtists, counted.totalGenres], [1, 1, 1])
        for index in [1, 0, 2] {
            try await db.deleteTracks(ids: [songs[index].id])
            let stats = try await db.fetchLibraryStats()
            let left = stats.totalTracks == 0 ? 0 : 1
            XCTAssertEqual([stats.totalAlbums, stats.totalArtists, stats.totalGenres], [left, left, left], "\(stats.totalTracks) songs left")
        }
        await db.close()
    }

    /// Opening such an album read every album of the library, a tenth of a second each time in a large Japanese or Russian one.
    /// Now it looks only where one of the spellings can stand.
    func testEverySpellingOfAnAlbumIsFoundWithoutReadingAll() async throws {
        for name in ["\u{C9}milie", "J\u{F3}ga", "\u{1EC7} vang", "\u{413}\u{440}\u{443}\u{43F}\u{43F}\u{430}", "\u{304C}\u{3063}\u{3053}\u{3046}", "\u{AC01}\u{D558}", "\u{591C}\u{306B}", "abc \u{E9}\u{E9}"] {
            var spellings: [String] = []
            for form in [name, name.lowercased(), name.uppercased(), name.capitalized, "\(name) "] {
                for spelling in [form.precomposedStringWithCanonicalMapping, form.decomposedStringWithCanonicalMapping]
                where !spellings.contains(where: { $0.utf8.elementsEqual(spelling.utf8) }) { spellings.append(spelling) }
            }
            if name.hasPrefix("\u{1EC7}") { spellings += ["e\u{323}\u{302} vang", "\u{EA}\u{323} vang", "\u{1EB9}\u{302} Vang"] }
            let db = try LibraryDatabase(inMemory: true)
            try await db.upsertTracks(spellings.enumerated().map { song("\($0)", "Bj\u{F6}rk", $1) } + [song("other", "Bj\u{F6}rk", "\(name)s")])
            for spelling in spellings {
                let found = try await db.fetchTracksForAlbum(album: spelling, albumArtist: "BJO\u{308}RK")
                XCTAssertEqual(found.count, spellings.count, "\(Array(spelling.unicodeScalars))")
            }
            await db.close()
        }
        XCTAssertEqual(LibraryDatabase.beginnings(ofSpellings: "\u{591C}\u{306B}1"), ["\u{591C}\u{306B}1"])
        XCTAssertTrue(LibraryDatabase.beginnings(ofSpellings: "J\u{F3}ga").allSatisfy { $0.count == 2 && $0.hasPrefix("J") })
    }

    /// The numbers of a library can come from a version that counted "\u{E9}" of one sign and of two apart. Its last song took the album
    /// away, and the count stayed one too high for good.
    func testTotalsOfAnEarlierVersionAreCountedAnewWhenTheyAreOff() async throws {
        let db = try LibraryDatabase(inMemory: true)
        let songs = [song("1", "Bjo\u{308}rk", "Jo\u{301}ga"), song("2", "A", "B")]
        try await db.upsertTracks(songs)
        try await db.writeTotalsLikeAnEarlierVersionForTesting()
        for left in [1, 0] {
            try await db.deleteTracks(ids: [songs[1 - left].id])
            let stats = try await db.fetchLibraryStats()
            XCTAssertEqual([stats.totalTracks, stats.totalAlbums, stats.totalArtists], [left, left, left])
        }
        await db.close()
    }

    private func song(
        _ path: String, _ artist: String, _ album: String, albumArtist: String? = nil, compilation: Bool = false
    ) -> Track {
        var track = Track(filePath: "/Music/\(path).flac", durationSeconds: 200, title: path)
        track.artists = artist.isEmpty ? [] : [artist]
        track.album = album
        track.albumArtists = albumArtist.map { [$0] } ?? []
        track.isCompilation = compilation
        return track
    }

    private func expectAlbums(_ expected: [String], from songs: [Track], line: UInt = #line) async throws {
        XCTAssertEqual(AlbumGrouper.group(tracks: songs).map { "\($0.albumArtist)|\($0.title)|\($0.trackCount)" }.sorted(), expected, line: line)
        XCTAssertEqual(LibraryDatabase.buildAlbums(from: songs).map { "\($0.albumArtist)|\($0.album)|\($0.trackCount)" }.sorted(), expected, line: line)

        let db = try LibraryDatabase(inMemory: true)
        try await db.upsertTracks(songs)
        let rows = try await db.fetchAlbumSummaries()
        XCTAssertEqual(rows.map { "\($0.albumArtist)|\($0.album)|\($0.trackCount)" }.sorted(), expected, line: line)
        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.totalAlbums, expected.count, line: line)
        for row in rows {
            let found = try await db.fetchTracksForAlbum(album: row.album, albumArtist: row.albumArtist)
            XCTAssertEqual(found.count, row.trackCount, line: line)
        }
    }
}

private extension LibraryDatabase {
    func writeTotalsLikeAnEarlierVersionForTesting() throws {
        try execute("""
        UPDATE library_stats_distinct SET key = 'bjo\u{308}rk|jo\u{301}ga' WHERE kind = 'album' AND key LIKE 'bj%';
        UPDATE library_stats_distinct SET key = 'bjo\u{308}rk' WHERE kind = 'artist' AND key LIKE 'bj%';
        """)
    }
}
