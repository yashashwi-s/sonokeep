import XCTest
@testable import SonoKeepCore

/// Above 10,000 songs the list of the Mac is read page by page from the database, below that it is sorted in memory. The
/// same click has to give the same list, and own tags have to say the same.
final class SmallAndLargeListsAgreeTests: XCTestCase {
    private let tags = [
        VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "custom(\"SHELF\") + \" \" + record_label"),
        VirtualTagDefinition(key: "stars", displayName: "Stars", expression: "if(rating >= 60, \"good\", \"other\")"),
    ] + VirtualTagDefinition.builtIns

    /// Every field differs, and every one that can be missing is missing somewhere. The titles follow the order in the database.
    private func library(_ count: Int = 360) -> [Track] {
        (0..<count).map { i in
            var song = Track(filePath: "/Music/\(i).flac", format: [.flac, .mp3, .wav, .alac][i % 4])
            song.title = String(format: "Song %04d", i)
            song.sortTitle = [nil, "", String(format: "Other %04d", count - i)][i % 3]
            song.artists = i % 7 == 0 ? ["Zoe", "Adam"] : ["Artist \(i % 11)"]
            song.sortArtist = i % 5 == 0 ? "" : nil
            song.albumArtists = ["Band \(i / 36)"]
            song.album = "Album \(i / 12 % 25)"
            song.sortAlbum = i % 24 < 12 ? "" : nil
            // The files come in the wrong order.
            song.trackNumber = i % 12 == 11 ? nil : 12 - i % 12
            song.discNumber = i % 12 < 6 ? 2 : 1
            song.genres = i % 13 == 0 ? [] : ["Genre \(i % 3)", "Live"]
            song.year = i % 6 == 0 ? nil : 1950 + i * 7 % 70
            song.durationSeconds = Double(60 + i * 31 % 997)
            song.dateAdded = Date(timeIntervalSince1970: Double(1_700_000_000 + i * 53 % 1_009))
            song.sampleRate = [44_100, 48_000, 96_000][i % 3]
            song.bitDepth = [16, 24][i / 3 % 2]
            song.bitrateKbps = i * 17 % 401
            song.composers = i % 4 == 0 ? [] : ["Composer \(i % 5)"]
            song.work = i % 8 == 0 ? nil : "Work \(i % 6)"
            song.movement = i % 9 == 0 ? nil : "Part \(i % 10)"
            song.conductors = [[], ["Karl"], ["Karl Böhm"], ["Karl", "Anna"], ["Zubin"]][i % 5]
            song.replayGainTrackDb = i % 3 == 0 ? Double(i % 23) - 11.5 : nil
            song.replayGainAlbumDb = i % 6 < 5 ? Double(i % 17) - 8 : nil
            song.dynamicRangeDR = i % 5 == 0 ? nil : 3 + i % 15
            song.spectralVerdict = i % 7 == 0 ? nil : SpectralVerdict.allCases[i % SpectralVerdict.allCases.count].rawValue
            song.rating = i % 6 * 20
            song.playCount = i * 11 % 367
            song.recordLabel = "Label \(i % 4)"
            song.customFields = i % 10 == 0 ? [:] : ["SHELF": ["Row \(i % 8)"]]
            return song
        }
    }

    /// Far down in the list a page begins with the album that stands there. The songs above it have to be counted right, also
    /// inside a long album, among songs without an album and at the end.
    func testPagesFarDownInTheListAreThoseOfTheWholeList() async throws {
        let db = try LibraryDatabase.inMemory()
        let songs = (0..<7_200).map { i in
            var song = Track(filePath: "/Music/\(i).flac", format: .flac, title: "Song \(i * 7 % 7_200)")
            let place = i % 40
            song.albumArtists = ["Band \(i / 40 % 23)"]
            // 900 songs on one album, 720 on none, and names that differ only in small and capital letters.
            song.album = i % 8 == 7 ? "Radio Hour" : i % 10 == 9 ? "" : place < 20 ? "Album \(i / 80)" : "ALBUM \(i / 80)"
            if i % 8 == 7 { song.albumArtists = ["Host"] }
            song.discNumber = [nil, 1, 2][place % 3]
            song.trackNumber = place % 11 == 0 ? nil : 40 - place
            return song
        }
        try await db.upsertTracks(songs)
        for field in ["album", "albumArtist"] {
            for ascending in [true, false] {
                let request = TrackListRequest(sort: TrackSortSpec(field: field, ascending: ascending))
                let whole = try await db.trackIDs(request, onlineOnly: false)
                XCTAssertEqual(whole.count, songs.count)
                for start in [4_990, 5_000, 5_001] + Array(stride(from: 5_003, to: 7_180, by: 97)) + [7_150, 7_199, 7_200, 9_000] {
                    let page = try await db.trackRows(request, offset: start, limit: 60).rows
                    XCTAssertEqual(page.map(\.id), Array(whole.dropFirst(start).prefix(60)), "\(field) \(ascending) from line \(start)")
                }
            }
        }
    }

    func testEveryColumnGivesTheSameOrderInSmallAndLargeLibraries() async throws {
        let db = try LibraryDatabase.inMemory()
        let songs = library()
        try await db.upsertTracks(songs)
        let store = VirtualizedTrackStore(database: db)
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        // Here songs with the same value run backwards too when the large list does.
        let shown: [String: (Track) -> String] = [
            "rating": { "\($0.rating)" }, "format": { $0.format.displayName }, "dynamicRange": { "\($0.dynamicRangeDR ?? -1)" },
            "playCount": { "\($0.playCount)" }, "duration": { "\($0.durationSeconds)" }, "dateAdded": { "\($0.dateAdded)" },
        ]
        for column in TableColumnConfig.defaults.map(\.id) + ["virtual:shelf", "virtual:stars", "virtual:gone"] {
            for ascending in [true, false] {
                let small = TrackListSorter.sorted(songs.shuffled(), by: column, ascending: ascending, virtualTags: tags)
                let sort = TrackSortSpec(field: column, ascending: ascending)
                let ids = try await store.orderedTrackIDs(sort: sort, onlineOnly: false, virtualTags: tags)
                let large = ids.compactMap { byID[$0] }
                let name = "\(column) \(ascending ? "up" : "down")"
                XCTAssertEqual(large.count, songs.count, name)
                if let text = shown[column] {
                    XCTAssertEqual(small.map(text), large.map(text), name)
                } else if small.map(\.id) != large.map(\.id) {
                    let row = zip(small, large).enumerated().first { $0.element.0.id != $0.element.1.id }
                    XCTFail("\(name): row \(row?.offset ?? 0) is \(row?.element.0.title ?? "") or \(row?.element.1.title ?? "")")
                }
                let page = try await store.fetchPage(offset: 100, limit: 60, sort: sort, virtualTags: tags)
                XCTAssertEqual(page.map(\.id), Array(ids[100..<160]), name)
            }
        }
        await db.close()
    }

    func testSongsWithoutAValueComeLastInBothDirections() async throws {
        let db = try LibraryDatabase.inMemory()
        let songs = library()
        try await db.upsertTracks(songs)
        let store = VirtualizedTrackStore(database: db)
        for (column, hasValue) in [
            ("year", { $0.year != nil }), ("dynamicRange", { $0.dynamicRange != nil }),
            ("replayGain", { $0.replayGainTrackDb != nil || $0.replayGainAlbumDb != nil }),
        ] as [(String, (TrackRowSummary) -> Bool)] {
            for ascending in [true, false] {
                let rows = try await store.fetchPage(offset: 0, limit: 360, sort: TrackSortSpec(field: column, ascending: ascending))
                let values = rows.map(hasValue)
                XCTAssertTrue(values.contains(false) && values.contains(true), column)
                XCTAssertFalse(values.drop { $0 }.contains(true), "\(column) \(ascending)")
            }
        }
        await db.close()
    }

    func testARowOfALargeLibraryKnowsWhatTheColumnsShow() async throws {
        var song = library(2)[1]
        song.discTotal = 2
        song.movementNumber = 3
        song.effectiveCutoffHz = 16_000
        song.replayGainTrackDb = nil
        song.replayGainAlbumDb = -7.5
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks([song])
        let row = try await VirtualizedTrackStore(database: db).fetchPage(offset: 0).first
        XCTAssertEqual(row?.discTotal, 2)
        XCTAssertEqual(row?.movementNumber, 3)
        XCTAssertEqual(row?.effectiveCutoffHz, 16_000)
        XCTAssertEqual(row?.replayGainAlbumDb, -7.5)
        await db.close()
    }

    /// Their columns were empty above 10,000 songs.
    func testOwnTagsSayTheSameInLargeLibraries() async throws {
        let db = try LibraryDatabase.inMemory()
        var songs = library()
        try await db.upsertTracks(songs)
        let store = VirtualizedTrackStore(database: db, pageSize: 100)
        let sort = TrackSortSpec(field: "title", ascending: true)
        func text(_ tag: VirtualTagDefinition, _ row: Int) -> String? {
            store.cachedTagText(tag, at: row, sort: sort, query: "", sourceID: nil)
        }
        func read(_ tags: [VirtualTagDefinition]) async -> Bool {
            await store.readTagTexts(tags, pageIndex: 1, sort: sort, query: "", sourceID: nil)
        }
        let early = await read(tags)
        XCTAssertFalse(early, "The page itself comes first")
        let rows = try await store.fetchPage(offset: 100, limit: 100, sort: sort)
        XCTAssertNil(text(tags[0], 100))
        let isRead = await read(tags)
        XCTAssertTrue(isRead)
        for tag in tags {
            for (index, row) in rows.enumerated() {
                let song = try XCTUnwrap(songs.first { $0.id == row.id })
                XCTAssertEqual(text(tag, 100 + index), VirtualTagEngine.shared.evaluate(definition: tag, for: song))
            }
        }
        XCTAssertTrue((100..<200).contains { text(tags[0], $0)?.hasPrefix("Row") == true })
        XCTAssertNil(text(tags[0], 20), "Another page")

        // A rating shows in the tag at once, without an empty moment.
        let place = try XCTUnwrap(songs.firstIndex { $0.id == rows[5].id })
        songs[place].rating = songs[place].rating >= 60 ? 0 : 100
        store.updateListeningMarks(of: [songs[place]], saved: false)
        XCTAssertEqual(text(tags[1], 105), songs[place].rating == 100 ? "good" : "other")
        XCTAssertEqual(text(tags[0], 105), VirtualTagEngine.shared.evaluate(definition: tags[0], for: songs[place]))

        // An edited tag and a tag nobody can read.
        var edited = tags[0]
        edited.expression = "upper(record_label)"
        XCTAssertNil(text(edited, 105))
        let broken = VirtualTagDefinition(key: "broken", displayName: "Broken", expression: "if(")
        let isEditedRead = await read([edited, broken])
        XCTAssertTrue(isEditedRead)
        XCTAssertEqual(text(edited, 105), songs[place].recordLabel?.uppercased())
        XCTAssertEqual(text(broken, 105), "")

        // An edited song.
        songs[place].customFields = ["SHELF": ["Attic"]]
        try await db.upsertTracks([songs[place]])
        store.invalidate()
        XCTAssertNil(text(tags[0], 105))
        _ = try await store.fetchPage(offset: 100, limit: 100, sort: sort)
        _ = await read([tags[0]])
        XCTAssertEqual(text(tags[0], 105), "Attic \(songs[place].recordLabel ?? "")")
        await db.close()
    }

    /// Scrolling past a page cancels it. Nothing is read for it any more.
    func testAPageThatWasScrolledPastIsNotRead() async throws {
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(library(50))
        let store = VirtualizedTrackStore(database: db)
        _ = try await store.fetchPage(offset: 0)
        let tags = tags
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.readTagTexts(tags, pageIndex: 0, sort: TrackSortSpec(), query: "", sourceID: nil)
        }
        let isRead = await task.value
        XCTAssertFalse(isRead)
        XCTAssertNil(store.cachedTagText(tags[0], at: 0, sort: TrackSortSpec(), query: "", sourceID: nil))
        await db.close()
    }
}
