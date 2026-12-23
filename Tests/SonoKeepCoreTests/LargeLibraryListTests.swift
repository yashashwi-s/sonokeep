import XCTest
@testable import SonoKeepCore

/// Every column of a large library sorts by what it shows, also inside a search, and all ways to read the list agree.
final class LargeLibraryListTests: XCTestCase {
    private var folder: URL!
    private var db: LibraryDatabase!
    private var store: VirtualizedTrackStore!
    private var tracks: [Track] = []
    private let source = LibrarySource(name: "Disk", rootPath: "/disk", watchEnabled: false)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepList-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        db = try LibraryDatabase(url: folder.appendingPathComponent("list.sqlite"))
        try await db.upsertSource(source)
        // Stored in a mixed order, so the order in the file never looks right by chance.
        for step in 0..<2_400 { tracks.append(song(step * 797 % 2_400)) }
        try await db.upsertTracks(tracks)
        store = VirtualizedTrackStore(database: db, pageSize: 100, maxCachedPages: 50)
    }

    private func song(_ i: Int) -> Track {
        var track = Track(filePath: "/disk/\(i).flac", format: i % 3 == 0 ? .mp3 : .flac)
        track.sourceID = i % 4 == 0 ? source.id : nil
        track.isOffline = i % 50 == 0
        track.fileSize = Int64(1_000 + i)
        track.dateAdded = Date(timeIntervalSince1970: Double(1_700_000_000 + i))
        track.sampleRate = [44_100, 96_000, 192_000][i % 3]
        track.bitrateKbps = 320 + i % 700
        track.durationSeconds = Double(100 + i % 77)
        track.title = i % 2 == 0 ? "Love \(i)" : "Lovely \(i)"
        track.artists = ["Artist \(i % 60)"]
        track.albumArtists = track.artists
        track.album = "Album \(i / 12)"
        track.trackNumber = i % 12 + 1
        track.discNumber = 1
        track.genres = [i % 5 == 0 ? "Rock" : "Jazz"]
        track.year = 1960 + i % 60
        track.movement = "Part \(i % 9)"
        track.conductors = ["Conductor \(i % 7)"]
        track.replayGainTrackDb = Double(i % 11 - 5)
        track.dynamicRangeDR = 5 + i % 10
        track.rating = i % 6 * 20
        track.playCount = i % 13
        track.spectralVerdict = SpectralVerdict.allCases[i % SpectralVerdict.allCases.count].rawValue
        return track
    }

    override func tearDown() async throws {
        await db.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func testSearchListsEveryWordThatBeginsWithTheText() async throws {
        let sort = TrackSortSpec(field: "title", ascending: true)
        let count = try await store.count(matching: "love")
        let rows = try await store.fetchPage(offset: 0, limit: 3_000, sort: sort, query: "love")
        XCTAssertEqual(count, 2_400, "“Lovely” begins with “love”")
        XCTAssertEqual(rows.count, count, "Every counted song has its row")
        assertSorted(rows.map(\.title), ascending: true)
        let anchors = try await store.alphabetIndexAnchors(sort: sort, query: "love")
        XCTAssertEqual(anchors.map(\.letter), ["L"])
    }

    func testEveryColumnSortsByItsValuesWithAndWithoutASearch() async throws {
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        let numbers: [String: (Track) -> Double] = [
            "trackNumber": { Double($0.trackNumber ?? 0) }, "year": { Double($0.year ?? 0) }, "duration": { $0.durationSeconds },
            "bitrate": { Double($0.bitrateKbps) }, "sampleRate": { Double($0.sampleRate) }, "rating": { Double($0.rating) },
            "playCount": { Double($0.playCount) }, "dynamicRange": { Double($0.dynamicRangeDR ?? 0) }, "replayGain": { $0.replayGainTrackDb ?? 0 },
            "dateAdded": { $0.dateAdded.timeIntervalSince1970 }, "virtual:decade": { Double(($0.year ?? 0) / 10) },
            "integrity": { Double(SpectralVerdict.resolved(from: $0.spectralVerdict).severityRank) }
        ]
        let texts: [String: (Track) -> String] = [
            "title": { $0.title }, "artist": { $0.artistDisplay }, "album": { $0.album }, "albumArtist": { $0.albumArtistDisplay },
            "genre": { $0.genreDisplay }, "movement": { $0.movement ?? "" }, "conductor": { $0.conductorDisplay }
        ]
        for query in ["", "love", "genre:rock", "year:>=1990", "-genre:rock", "album:\"Album 7\""] {
            let expected = try await store.count(matching: query)
            for field in Array(numbers.keys) + Array(texts.keys) {
                for ascending in [true, false] {
                    let sort = TrackSortSpec(field: field, ascending: ascending)
                    let rows = try await store.fetchPage(offset: 0, limit: 3_000, sort: sort, query: query).compactMap { byID[$0.id] }
                    let name = "\(field) \(ascending ? "up" : "down") in “\(query)”"
                    XCTAssertEqual(rows.count, expected, name)
                    XCTAssertEqual(Set(rows.map(\.id)).count, expected, name)
                    if let value = numbers[field] {
                        let values = rows.map(value)
                        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { ascending ? $0 <= $1 : $0 >= $1 }, name)
                    } else if let value = texts[field] {
                        assertSorted(rows.map(value), ascending: ascending, name)
                    }
                }
            }
        }
    }

    func testAlbumsFromZToAStillPlayFromTheFirstTrack() async throws {
        let sort = TrackSortSpec(field: "album", ascending: false)
        for query in ["", "love"] {
            let rows = try await store.fetchPage(offset: 0, limit: 3_000, sort: sort, query: query)
            XCTAssertEqual(rows.first?.album, "Album 199")
            for album in stride(from: 0, to: 2_400, by: 12) {
                XCTAssertEqual(rows[album..<album + 12].compactMap(\.trackNumber), Array(1...12))
            }
        }
    }

    func testSelectionQueueTotalsAndLettersAgreeWithTheRows() async throws {
        let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        for query in ["", "love", "genre:rock", "year:1996", "-genre:rock", "ove"] {
            for sourceID in [nil, source.id] {
                for field in ["title", "album", "bitrate", "year"] {
                    let sort = TrackSortSpec(field: field, ascending: false)
                    let name = "“\(query)” by \(field)"
                    store.invalidate()
                    let rows = try await store.fetchPage(offset: 0, limit: 3_000, sort: sort, query: query, sourceID: sourceID)
                    let ids = rows.map(\.id)
                    guard !ids.isEmpty else { XCTFail("Nothing found: \(name)"); continue }
                    store.invalidate()
                    let queue = try await store.orderedTrackIDs(query: query, sourceID: sourceID, sort: sort, onlineOnly: false)
                    XCTAssertEqual(queue, ids, name)
                    let online = try await store.orderedTrackIDs(query: query, sourceID: sourceID, sort: sort)
                    XCTAssertEqual(online, ids.filter { byID[$0]?.isOffline == false }, name)
                    let lines = IndexSet([0, ids.count / 2, ids.count - 1])
                    let selected = try await store.trackIDs(atRowIndexes: lines, sort: sort, query: query, sourceID: sourceID)
                    XCTAssertEqual(selected, lines.map { ids[$0] }, name)
                    let reordered = try await store.orderedTrackIDs(matching: Set(selected), sort: sort, query: query, sourceID: sourceID)
                    XCTAssertEqual(reordered, selected, name)
                    let totals = try await store.scopeAggregateStats(query: query, sourceID: sourceID)
                    XCTAssertEqual(totals.count, ids.count, name)
                    XCTAssertEqual(totals.totalBytes, ids.compactMap { byID[$0]?.fileSize }.reduce(0, +), name)
                    let count = try await store.count(matching: query, sourceID: sourceID)
                    XCTAssertEqual(count, ids.count, name)
                    for anchor in try await store.alphabetIndexAnchors(sort: sort, query: query, sourceID: sourceID) {
                        let row = rows[anchor.firstRowIndex]
                        XCTAssertEqual(LibraryDatabase.alphabetBucket(for: field == "title" ? row.title : row.album), anchor.letter, name)
                    }
                }
            }
        }
    }

    func testLinesPastTheEndAndEmptyResultsAreHarmless() async throws {
        let sort = TrackSortSpec(field: "title", ascending: true)
        let none = try await store.fetchPage(offset: 0, limit: 100, sort: sort, query: "nothingLikeThis")
        XCTAssertTrue(none.isEmpty)
        let past = try await store.fetchPage(offset: 5_000, limit: 100, sort: sort, query: "love")
        XCTAssertTrue(past.isEmpty)
        let ids = try await store.trackIDs(atRowIndexes: IndexSet(2_399..<2_600), sort: sort, query: "love")
        XCTAssertEqual(ids.count, 1)
        let foreign = try await store.orderedTrackIDs(matching: [UUID()], sort: sort, query: "love")
        XCTAssertTrue(foreign.isEmpty)
        let totals = try await store.scopeAggregateStats(query: "nothingLikeThis")
        XCTAssertEqual(totals.count, 0)
    }

    func testChangesShowInListsReadBefore() async throws {
        let sort = TrackSortSpec(field: "rating", ascending: false)
        _ = try await store.fetchPage(offset: 0, limit: 100, sort: sort, query: "rating:0")
        let before = try await store.count(matching: "rating:0")
        var track = try XCTUnwrap(tracks.first { $0.rating == 0 })
        track.rating = 100
        try await db.upsertTracks([track])
        store.updateListeningMarks(of: [track], saved: true)
        let after = try await store.count(matching: "rating:0")
        XCTAssertEqual(after, before - 1)
        let rows = try await store.fetchPage(offset: 0, limit: 3_000, sort: sort, query: "rating:0")
        XCTAssertFalse(rows.contains { $0.id == track.id })

        try await db.deleteTracks(ids: [track.id])
        store.invalidate()
        let rest = try await store.count(matching: "love")
        XCTAssertEqual(rest, 2_399)
    }

    private func assertSorted(_ values: [String], ascending: Bool, _ name: String = "", line: UInt = #line) {
        let wrong: ComparisonResult = ascending ? .orderedDescending : .orderedAscending
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != wrong }, name, line: line)
    }
}
