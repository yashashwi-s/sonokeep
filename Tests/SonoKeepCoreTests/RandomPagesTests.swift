import XCTest
@testable import SonoKeepCore

/// Random libraries: what a large library reads page by page, for every column, both directions and every kind of filter, against
/// the same songs sorted and filtered one by one in memory.
///
/// `SONOKEEP_PAGES_ROUNDS` runs more rounds, `SONOKEEP_PAGES_START` starts from another round.
final class RandomPagesTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 11 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<max(1, limit), using: &self) }
        mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
        mutating func pick<T>(_ values: [T]) -> T { values[below(values.count)] }
    }

    private static let names = [
        "Émilie", "émilie", "E\u{301}milie", "Zoë", "zoe", "The Band", "Band, The", "10 cc", "2 Unlimited", "Ágætis byrjun", "ágætis Byrjun", "夜",
        "がっこう", "か\u{3099}っこう", "Группа", "группа", "", "A", "a", "Ａ", "ß", "ss", "[Untitled]", "\"Heroes\"", "; ", "!!!", "Live", "live",
    ]
    /// All but Monkey's Audio, which a large library puts under the "ape" it is stored as.
    private static let formats = AudioFormat.allCases.filter { $0 != .ape }
    private let tags = [
        VirtualTagDefinition(key: "stars", displayName: "Stars", expression: "if(rating >= 60, \"good\", \"other\")"),
    ] + VirtualTagDefinition.builtIns

    private func library(_ count: Int, sources: [LibrarySource], _ random: inout Random) -> [Track] {
        (0..<count).map { n in
            func name(_ random: inout Random) -> String { random.pick(Self.names) }
            func maybe<T>(_ value: T, _ random: inout Random) -> T? { random.chance(30) ? nil : value }
            var song = Track(filePath: "/Music/\(n).x", format: random.pick(Self.formats), title: name(&random))
            song.sourceID = random.pick(sources).id
            song.isOffline = random.chance(15)
            song.fileSize = Int64(random.below(1 << 40))
            song.sortTitle = random.chance(70) ? nil : name(&random)
            song.artists = (0..<random.below(3)).map { _ in name(&random) }
            song.sortArtist = random.chance(70) ? nil : name(&random)
            song.album = name(&random)
            song.sortAlbum = random.chance(70) ? nil : name(&random)
            song.albumArtists = random.chance(50) ? [] : [name(&random)]
            song.sortAlbumArtist = random.chance(70) ? nil : name(&random)
            song.isCompilation = random.chance(10)
            song.discNumber = maybe(1 + random.below(2), &random)
            song.trackNumber = maybe(1 + random.below(9), &random)
            song.genres = (0..<random.below(3)).map { _ in name(&random) }
            song.composers = (0..<random.below(2)).map { _ in name(&random) }
            song.work = maybe(name(&random), &random)
            song.movement = maybe(name(&random), &random)
            song.conductors = (0..<random.below(3)).map { _ in random.pick(["Abbado", "Böhm", "bohm", "von Karajan", "Émilie", "小澤"]) }
            song.year = maybe(1990 + random.below(9), &random)
            song.durationSeconds = Double(random.below(500)) / 3
            song.bitrateKbps = random.below(5) * 100
            song.sampleRate = random.pick([44_100, 96_000])
            song.bitDepth = random.pick([16, 24])
            song.rating = random.below(6) * 20
            song.playCount = random.below(5)
            song.isLoved = random.chance(20)
            song.dynamicRangeDR = maybe(random.below(20), &random)
            song.replayGainTrackDb = maybe(Double(random.below(9)) - 7.5, &random)
            song.replayGainAlbumDb = maybe(Double(random.below(9)) - 7.5, &random)
            song.spectralVerdict = maybe(random.pick(SpectralVerdict.allCases).rawValue, &random)
            song.dateAdded = Date(timeIntervalSince1970: 1_700_000_000 + Double(random.below(40)))
            return song
        }
    }

    /// What a column shows and sorts by. Songs with the same value may stand in any order, the ones of an album may not.
    private func values(_ field: String, _ songs: [Track]) -> [UUID: String] {
        func filled(_ name: String?) -> String? { name?.isEmpty == false ? name : nil }
        func ranked(_ text: (Track) -> String, _ rest: (Track) -> String = { _ in "" }) -> [UUID: String] {
            let ranks = TextOrder.ranks(of: songs.map(text))
            return Dictionary(uniqueKeysWithValues: zip(songs, ranks).map { ($0.id, "\($1) \(rest($0))") })
        }
        func plain(_ value: (Track) -> String) -> [UUID: String] { Dictionary(uniqueKeysWithValues: songs.map { ($0.id, value($0)) }) }
        let album = { (song: Track) in filled(song.sortAlbum) ?? song.album }
        let albumRanks = Dictionary(uniqueKeysWithValues: zip(songs, TextOrder.ranks(of: songs.map(album))).map { ($0.id, $1) })
        let place = { (song: Track) in "\(albumRanks[song.id] ?? 0) \(song.discNumber ?? 1) \(song.trackNumber ?? 0)" }
        if field.hasPrefix("virtual:"), let tag = tags.first(where: { $0.key == field.dropFirst("virtual:".count) }) {
            return ranked({ VirtualTagEngine.shared.evaluate(definition: tag, for: $0) }, place)
        }
        let workRanks = Dictionary(uniqueKeysWithValues: zip(songs, TextOrder.ranks(of: songs.map { $0.work ?? "" })).map { ($0.id, $1) })
        switch field {
        case "title": return ranked { filled($0.sortTitle) ?? $0.displayTitle }
        case "artist": return ranked { filled($0.sortArtist) ?? $0.artistDisplay }
        case "albumArtist": return ranked({ filled($0.sortAlbumArtist) ?? $0.albumArtistDisplay }, place)
        case "genre": return ranked { $0.genreDisplay }
        case "composer": return ranked({ filled($0.sortComposer) ?? $0.composerDisplay }, { "\(workRanks[$0.id] ?? 0)" })
        case "work": return ranked { $0.work ?? "" }
        case "movement": return ranked { $0.movement ?? "" }
        case "conductor": return ranked { $0.conductorDisplay }
        case "format": return plain { $0.format.displayName }
        case "trackNumber": return plain { "\($0.discNumber ?? 1) \($0.trackNumber ?? 999_999)" }
        case "year": return plain { "\($0.year ?? -1)" }
        case "duration": return plain { "\($0.effectiveDurationSeconds)" }
        case "rating": return plain { "\($0.rating)" }
        case "playCount": return plain { "\($0.playCount)" }
        case "bitrate": return plain { "\($0.bitrateKbps)" }
        case "sampleRate": return plain { "\($0.sampleRate) \($0.bitDepth)" }
        case "dynamicRange": return plain { "\($0.dynamicRangeDR ?? -1)" }
        case "replayGain": return plain { "\($0.replayGainTrackDb ?? $0.replayGainAlbumDb ?? -999)" }
        case "integrity": return plain { "\(SpectralVerdict.resolved(from: $0.spectralVerdict).severityRank)" }
        case "dateAdded": return plain { "\($0.dateAdded.timeIntervalSince1970)" }
        default: return plain(place)
        }
    }

    func testEveryColumnAndFilterGivesTheSameListPageByPage() async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_PAGES_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + (environment["SONOKEEP_PAGES_ROUNDS"].flatMap(Int.init) ?? 3)) {
            var random = Random(round)
            let db = try LibraryDatabase.inMemory()
            let sources = (0..<2).map { LibrarySource(name: "Folder \($0)", rootPath: "/\($0)", watchEnabled: false) }
            for source in sources { try await db.upsertSource(source) }
            let written = library(150 + random.below(100), sources: sources, &random)
            // Some songs are taken out and written again, so that the numbers of the rows are not those of the list.
            try await db.upsertTracks(written)
            try await db.deleteTracks(ids: written.filter { _ in random.chance(10) }.map(\.id))
            let songs = try await db.fetchAllTracks()
            let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
            let store = VirtualizedTrackStore(database: db, pageSize: 1 + random.below(60), maxCachedPages: 4)
            let filters: [(query: String, source: UUID?)] = [
                ("", nil), ("", sources[0].id), ("rating:>=60", nil), ("loved:yes", sources[1].id), ("year:1990-1994 -loved:yes", nil),
                ("format:lossless", sources[0].id), ("year:1700", nil),
            ]
            for column in TableColumnConfig.defaults.map(\.id) + ["virtual:stars"] {
                for ascending in [true, false] {
                    let filter = random.pick(filters)
                    let label = "round \(round), \(column) \(ascending ? "up" : "down"), “\(filter.query)”"
                    let query = SearchQueryParser.parse(filter.query)
                    let expected = songs.filter { (filter.source == nil || $0.sourceID == filter.source) && query.matches(track: $0) }
                    let small = TrackListSorter.sorted(expected, by: column, ascending: ascending, virtualTags: tags)
                    let sort = TrackSortSpec(field: column, ascending: ascending)
                    var pages: [UUID] = []
                    while true {
                        let page = try await store.fetchPage(offset: pages.count, limit: 1 + random.below(90), sort: sort, query: filter.query,
                                                             sourceID: filter.source, virtualTags: tags)
                        if page.isEmpty { break }
                        pages += page.map(\.id)
                    }
                    XCTAssertEqual(pages.count, small.count, label)
                    XCTAssertEqual(Set(pages), Set(small.map(\.id)), "\(label): a song twice or none at all")
                    let shown = values(column, songs)
                    let wanted = small.map { shown[$0.id] ?? "" }, got = pages.map { shown[$0] ?? "" }
                    if let row = zip(wanted, got).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
                        XCTFail("\(label): row \(row) has \(got[row]) instead of \(wanted[row])")
                    }
                    // Whatever else asks for the same list has to see the same one.
                    let count = try await store.count(matching: filter.query, sourceID: filter.source, virtualTags: tags)
                    let queue = try await store.orderedTrackIDs(query: filter.query, sourceID: filter.source, sort: sort, onlineOnly: false, virtualTags: tags)
                    let online = try await store.orderedTrackIDs(query: filter.query, sourceID: filter.source, sort: sort, virtualTags: tags)
                    let totals = try await store.scopeAggregateStats(query: filter.query, sourceID: filter.source, virtualTags: tags)
                    XCTAssertEqual(count, pages.count, label)
                    XCTAssertEqual(queue, pages, label)
                    XCTAssertEqual(online, pages.filter { byID[$0]?.isOffline == false }, label)
                    XCTAssertEqual(totals.count, pages.count, label)
                    XCTAssertEqual(totals.totalBytes, expected.map(\.fileSize).reduce(0, +), label)
                    let lines = IndexSet(pages.indices.filter { _ in random.chance(20) })
                    let picked = try await store.trackIDs(atRowIndexes: lines, sort: sort, query: filter.query, sourceID: filter.source, virtualTags: tags)
                    XCTAssertEqual(picked, lines.map { pages[$0] }, label)
                    let back = try await store.rowIndexes(forTrackIDs: Set(picked), sort: sort, query: filter.query, sourceID: filter.source, virtualTags: tags)
                    XCTAssertEqual(back, lines, label)
                    if testRun?.failureCount ?? 0 > 0, environment["SONOKEEP_PAGES_ALL"] == nil { return }
                }
            }
            await db.close()
        }
    }
}
