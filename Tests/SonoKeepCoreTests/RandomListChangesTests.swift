import SQLite3
import XCTest
@testable import SonoKeepCore

/// Changes a library in random, repeatable order and asks for lists in between. What the lists keep in memory has to
/// give the answers of a plain walk through all songs, also when songs change while pages are being read.
///
/// `SONOKEEP_LISTS_ROUNDS` runs more rounds, `SONOKEEP_LISTS_START` starts from another round.
final class RandomListChangesTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0xD134_2543_DE82_EF95 &+ 1 }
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

    private struct Question {
        var query = "", source: UUID?, sort = TrackSortSpec()
    }

    private static let names = ["Blue", "blue", "Café", "cafe\u{301}", "Über", "The Night", "10", "9", "夜に", "Группа", "", "AC/DC", "Zoo", "love"]
    private static let sorts = [
        "title", "artist", "album", "albumArtist", "genre", "composer", "work", "year", "duration", "format", "rating", "playCount", "skipCount",
        "dateAdded", "lastPlayed", "dynamicRange", "filePath", "integrity", "trackNumber", "bitrate", "dateModified", "virtual:mine", "virtual:decade"
    ]
    private static let queries = [
        "", "", "", "blue", "caf", "night", "zoo", "oup", "rating:>=3", "rating:0", "loved:yes", "loved:no", "plays:>0", "skips:0", "played:never",
        "offline:yes", "offline:no", "year:1990-1995", "format:flac", "blue rating:>=2", "blue OR loved:yes", "-loved:yes", "artist:zoo",
        "virtual:mine:high", "-virtual:mine:high", "virtual:decade:1990s"
    ]
    private static let expressions = [
        "if(rating >= 60, \"high\", \"low\")", "if(play_count > 0, \"high\", \"low\")", "if(is_loved, \"high\", \"\")", "upper(artist)",
        "if(year > 1994, \"high\", \"low\")", "if(skip_count > 0, \"high\", \"10\")"
    ]

    func testListsStayRightWhileTheLibraryChanges() async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_LISTS_START"].flatMap(Int.init) ?? 0
        for round in start..<(start + (environment["SONOKEEP_LISTS_ROUNDS"].flatMap(Int.init) ?? 2)) {
            try await check(round: round)
        }
        XCTAssertTrue(problems.isEmpty, problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: " ¦ "))
    }

    /// The first example of every kind of fault.
    private var problems: [String: String] = [:]

    private func same<T: Equatable>(_ found: T, _ expected: T, _ kind: String, _ field: String, _ detail: String) {
        let kind = "\(kind) by \(field)"
        guard found != expected, problems[kind] == nil else { return }
        if let found = found as? [UUID], let expected = expected as? [UUID] {
            let place = zip(found, expected).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(found.count, expected.count)
            problems[kind] = "\(detail): \(found.count) songs, \(Set(found).count) different ones, instead of \(expected.count), wrong from line \(place)"
        } else {
            problems[kind] = "\(detail): \(found) instead of \(expected)"
        }
    }

    private func check(round: Int) async throws {
        var random = Random(round)
        let db = try LibraryDatabase.inMemory()
        // Above a thousand songs the lists are made in another way.
        let isLarge = round % 8 == 1
        let stores = [VirtualizedTrackStore(database: db, pageSize: isLarge ? 250 : 7, maxCachedPages: 4),
                      VirtualizedTrackStore(database: db, pageSize: isLarge ? 400 : 10, maxCachedPages: 50)]
        var sources = (0..<3).map { LibrarySource(name: ["Blue disk", "NAS", "Zoo"][$0], rootPath: "/disk/\($0)", watchEnabled: false) }
        for source in sources { try await db.upsertSource(source) }
        var tags = VirtualTagDefinition.builtIns + [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: Self.expressions[0])]
        var number = 0
        var steps: [String] = []
        var asked: [Question] = []

        func newSong() -> Track {
            number += 1
            let source = random.pick(sources)
            var track = Track(filePath: "\(source.rootPath)/\(random.pick(["A", "B"]))/\(number).x", format: random.pick([.flac, .mp3, .alac]),
                              durationSeconds: Double(random.below(500)), title: random.pick(Self.names), artists: [random.pick(Self.names)],
                              album: random.pick(Self.names))
            track.sourceID = source.id
            track.year = random.chance(20) ? nil : 1988 + random.below(12)
            track.discNumber = random.chance(50) ? nil : 1 + random.below(2)
            track.trackNumber = random.chance(20) ? nil : 1 + random.below(5)
            track.genres = [random.pick(Self.names)]
            track.composers = random.chance(50) ? [random.pick(Self.names)] : []
            track.work = random.chance(50) ? random.pick(Self.names.filter { !$0.isEmpty }) : nil
            track.fileSize = Int64(random.below(1_000_000))
            track.bitrateKbps = random.below(4) * 100
            track.rating = random.below(6) * 20
            track.dynamicRangeDR = random.chance(50) ? random.below(4) : nil
            track.dateAdded = Date(timeIntervalSince1970: Double(1_000_000 + random.below(20) * 1_000))
            track.dateModified = track.dateAdded
            return track
        }
        try await db.upsertTracks((0..<(isLarge ? 1_150 : 45)).map { _ in newSong() })

        for step in 0..<(isLarge ? 1 : 16) {
            // Lists somebody still reads while the change happens. Their answers may be of either state, and must not stay.
            let running: [Task<Void, Never>] = random.chance(50) ? stores.map { store in
                let question = asked.last ?? Question(), tags = tags, page = random.below(4)
                return Task {
                    for index in [page, 0, page + 1] {
                        _ = try? await store.prefetchPage(pageIndex: index, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                    }
                    _ = try? await store.count(matching: question.query, sourceID: question.source, virtualTags: tags)
                    _ = try? await store.alphabetIndexAnchors(sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                }
            } : []

            let all = try await db.fetchAllTracks(sort: TrackSortSpec(field: "filePath"))
            let chosen = Array(all.shuffled(using: &random).prefix(1 + random.below(5)))
            /// Tells the stores what the app tells them.
            func tell(_ fields: VirtualizedTrackStore.ListeningMarkFields?) async throws {
                let now = try await db.fetchTracks(ids: chosen.map(\.id))
                for store in stores {
                    if let fields { store.updateListeningMarks(of: now, saved: true, changedFields: fields) } else { store.invalidate() }
                }
            }
            switch random.below(14) {
            case 0, 1:
                steps.append("add")
                try await db.upsertTracks((0..<(1 + random.below(9))).map { _ in newSong() })
                try await tell(nil)
            case 2, 3:
                steps.append("edit")
                try await db.upsertTracks(chosen.map { old in
                    var track = newSong()
                    (track.id, track.filePath, track.sourceID) = (old.id, old.filePath, old.sourceID)
                    return track
                })
                try await tell(nil)
            case 4, 5:
                let rating = random.below(6) * 20
                steps.append("rate \(rating)")
                // The stars change on screen before they are saved.
                for store in stores { store.updateListeningMarks(of: chosen.map { var track = $0; track.rating = rating; return track }, saved: false) }
                try await db.setTracksRating(trackIDs: chosen.map(\.id), rating: rating)
                try await tell(.ratingAndLoved)
            case 6:
                steps.append("love")
                try await db.setTracksLoved(trackIDs: chosen.map(\.id), isLoved: random.chance(60))
                try await tell(.ratingAndLoved)
            case 7, 8:
                let isWhole = random.chance(60)
                steps.append(isWhole ? "play" : "skip")
                for track in chosen { try await db.recordPlay(trackID: track.id, completed: isWhole, playedAt: Date(timeIntervalSince1970: Double(random.below(9_000)))) }
                try await tell(.playCounts)
            case 9:
                steps.append("delete")
                try await db.deleteTracks(ids: chosen.map(\.id))
                try await tell(nil)
            case 10:
                steps.append("offline")
                try await db.markSourceOffline(sourceID: random.pick(sources).id, isOffline: random.chance(60))
                try await tell(nil)
            case 11:
                let index = random.below(3)
                if random.chance(30) {
                    steps.append("remove folder")
                    try await db.deleteSource(id: sources[index].id, deleteTracks: true)
                    sources[index] = LibrarySource(name: random.pick(["Blue disk", "Night"]), rootPath: "/disk/new \(step)", watchEnabled: false)
                    try await db.upsertSource(sources[index])
                    try await db.upsertTracks((0..<9).map { _ in newSong() })
                } else {
                    steps.append("move folder")
                    let root = sources[index].rootPath
                    try await db.updateTrackPathsForDirectoryRename(sourceID: sources[index].id, oldPrefix: root + "/A", newPrefix: root + "/zoo \(step)")
                }
                try await tell(nil)
            default:
                // The app only hands over the new definitions.
                steps.append("change the custom tag")
                tags[tags.count - 1].expression = random.pick(Self.expressions)
            }
            for task in running { await task.value }

            let tracks = try await db.tracksByRow()
            let compiled = try tags.map { try VirtualTagEngine.shared.compile($0) }
            let labels = Dictionary(uniqueKeysWithValues: tracks.map { song in
                (song.track.id, Dictionary(uniqueKeysWithValues: compiled.map { ($0.key, $0.evaluate(for: song.track)) }))
            })
            for _ in 0..<4 {
                var question = Question(query: random.pick(Self.queries), source: random.chance(25) ? random.pick(sources).id : nil,
                                        sort: TrackSortSpec(field: random.pick(Self.sorts), ascending: random.chance(50)))
                // Lists that were asked for before may still be kept.
                if !asked.isEmpty, random.chance(60) { question = random.pick(asked.suffix(6)) }
                asked.append(question)
                let store = random.pick(stores)
                let label = "round \(round) step \(step) “\(question.query)” by \(question.sort.field) \(question.sort.ascending) source \(question.source != nil) after \(steps.suffix(5))"

                let words = SearchQueryParser.parse(question.query)
                var isListed = { (track: Track) in
                    words.isEmpty || words.matches(track: track, virtualTags: labels[track.id] ?? [:],
                                                   sourceName: track.sourceID.flatMap { id in sources.first { $0.id == id }?.name })
                }
                if words.ftsMatchQuery() != nil {
                    // Which songs a word finds is a rule of its own and tested in RandomSearchTests.
                    let found = try await db.searchTrackIDs(query: words, sourceID: question.source, virtualTags: tags)
                    isListed = { found.contains($0.id) }
                }
                let expected = Self.inOrder(tracks, by: question.sort, labels: labels).filter {
                    isListed($0) && (question.source == nil || $0.sourceID == question.source)
                }
                let ids = expected.map(\.id)

                // The pages one after another, starting anywhere.
                var rows: [TrackRowSummary] = []
                let size = store.pageSize, pages = expected.count / size + 2
                var inPages = Array(repeating: [TrackRowSummary](), count: pages)
                for page in (0..<pages).shuffled(using: &random) {
                    inPages[page] = try await store.prefetchPage(pageIndex: page, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                }
                rows = inPages.flatMap { $0 }
                same(rows.map(\.id), ids, "pages", question.sort.field, label)
                for (row, track) in zip(rows, expected) where row.id == track.id {
                    if row.rating != track.rating || row.loved != track.isLoved || row.playCount != track.playCount || row.isOffline != track.isOffline
                        || row.title != track.displayTitle || row.album != track.album || row.year != track.year {
                        same(row.id.uuidString, "new values", "row", question.sort.field, label)
                    }
                }
                let offset = random.below(ids.count + 3), limit = random.below(30)
                let part = try await store.fetchPage(offset: offset, limit: limit, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                same(part.map(\.id), Array(ids.dropFirst(offset).prefix(limit)), "part", question.sort.field, label)
                let count = try await store.count(matching: question.query, sourceID: question.source, virtualTags: tags)
                same(count, ids.count, "count", question.sort.field, label)
                let totals = try await store.scopeAggregateStats(query: question.query, sourceID: question.source, virtualTags: tags)
                same(totals.count, ids.count, "totals", question.sort.field, label)
                same(totals.totalBytes, expected.reduce(0) { $0 + $1.fileSize }, "bytes", question.sort.field, label)
                same((totals.durationSeconds * 10).rounded(), (expected.reduce(0) { $0 + $1.durationSeconds } * 10).rounded(), "length", question.sort.field, label)
                let queue = try await store.orderedTrackIDs(query: question.query, sourceID: question.source, sort: question.sort, virtualTags: tags)
                same(queue, expected.filter { !$0.isOffline }.map(\.id), "queue", question.sort.field, label)
                let some = Set(tracks.shuffled(using: &random).prefix(12).map(\.track.id))
                let selected = try await store.orderedTrackIDs(matching: some, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                same(selected, ids.filter(some.contains), "selection", question.sort.field, label)
                let places = try await store.rowIndexes(forTrackIDs: some, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                same(places, IndexSet(ids.indices.filter { some.contains(ids[$0]) }), "places", question.sort.field, label)
                let lines = IndexSet((0..<5).map { _ in random.below(ids.count + 2) })
                let atLines = try await store.trackIDs(atRowIndexes: lines, sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                same(atLines, lines.filter { $0 < ids.count }.map { ids[$0] }, "lines", question.sort.field, label)
                let anchors = try await store.alphabetIndexAnchors(sort: question.sort, query: question.query, sourceID: question.source, virtualTags: tags)
                if let key = Self.letterKeys[question.sort.field] {
                    var letters = Set<String>()
                    let plain = expected.enumerated().compactMap { line, track -> AlphabetIndexAnchor? in
                        let letter = LibraryDatabase.alphabetBucket(for: key(track))
                        return letters.insert(letter).inserted ? AlphabetIndexAnchor(letter: letter, firstRowIndex: line) : nil
                    }
                    same(anchors, plain, "letters", question.sort.field, label)
                }
            }
        }
        await db.close()
    }

    private func threeSongs() -> [Track] {
        ["Alpha", "Beta", "Gamma"].enumerated().map { index, artist in
            var track = Track(filePath: "/disk/\(index).flac", format: .flac, title: "Song \(index)", artists: [artist], album: "Album \(index)")
            track.year = 2000 - index
            return track
        }
    }

    /// The app hands over the new definitions and asks again, nothing else in the library has changed.
    func testAnEditedCustomTagSortsAndFindsAtOnce() async throws {
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(threeSongs())
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let sort = TrackSortSpec(field: "virtual:mine")
        for (expression, artists, query, number) in [("artist", ["Alpha", "Beta", "Gamma"], "virtual:mine:alpha", 1), ("year", ["Gamma", "Beta", "Alpha"], "virtual:mine:alpha", 0)] {
            let tags = [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: expression)]
            let rows = try await store.fetchPage(offset: 0, limit: 3, sort: sort, virtualTags: tags)
            XCTAssertEqual(rows.map(\.artist), artists, expression)
            XCTAssertEqual(store.cachedRow(at: 0, sort: sort)?.artist, artists[0], expression)
            let count = try await store.count(matching: query, virtualTags: tags)
            XCTAssertEqual(count, number, expression)
        }
        await db.close()
    }

    func testARatingMovesSongsInAListSortedByACustomTagOfRatings() async throws {
        let db = try LibraryDatabase.inMemory()
        var tracks = threeSongs()
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let tags = VirtualTagDefinition.builtIns + [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: "star_rating")]
        let byStars = TrackSortSpec(field: "virtual:mine"), byDecade = TrackSortSpec(field: "virtual:decade")
        for sort in [byStars, byDecade] { _ = try await store.fetchPage(offset: 0, limit: 3, sort: sort, virtualTags: tags) }
        try await db.setTracksRating(trackIDs: [tracks[0].id], rating: 100)
        tracks[0].rating = 100
        store.updateListeningMarks(of: [tracks[0]], saved: true)
        XCTAssertEqual(store.cachedRow(at: 2, sort: byDecade)?.rating, 100, "a list the stars do not move stays on screen")
        let rows = try await store.fetchPage(offset: 0, limit: 3, sort: byStars, virtualTags: tags)
        XCTAssertEqual(rows.map(\.artist), ["Beta", "Gamma", "Alpha"])
        await db.close()
    }

    func testASkipMovesSongsInAListSortedBySkips() async throws {
        let db = try LibraryDatabase.inMemory()
        let tracks = threeSongs()
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 2, maxCachedPages: 8)
        let sort = TrackSortSpec(field: "skipCount", ascending: false)
        _ = try await store.fetchPage(offset: 0, limit: 3, sort: sort)
        try await db.recordPlay(trackID: tracks[2].id, completed: false)
        let skipped = try await db.fetchTracks(ids: [tracks[2].id])
        store.updateListeningMarks(of: skipped, saved: true, changedFields: .playCounts)
        let rows = try await store.fetchPage(offset: 0, limit: 3, sort: sort)
        XCTAssertEqual(rows.map(\.artist), ["Gamma", "Alpha", "Beta"])
        await db.close()
    }

    private static let letterKeys: [String: (Track) -> String] = [
        "title": { $0.displayTitle }, "artist": { $0.artistDisplay }, "album": { $0.album }, "genre": { $0.genreDisplay }, "work": { $0.work ?? "" }
    ]

    /// The order of the list, song by song. Same places are decided by the row number.
    private static func inOrder(_ tracks: [(row: Int64, track: Track)], by sort: TrackSortSpec, labels: [UUID: [String: String]]) -> [Track] {
        typealias Order = ((row: Int64, track: Track), (row: Int64, track: Track)) -> ComparisonResult
        // Nothing comes before every number.
        func number(_ key: @escaping (Track) -> Double?) -> Order {
            { a, b in
                let a = key(a.track) ?? -.infinity, b = key(b.track) ?? -.infinity
                return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
            }
        }
        func text(_ key: @escaping (Track) -> String) -> Order {
            // There are few different texts, so each is compared once and not for every song.
            var places: [String: Int] = [:]
            var last: String?, place = 0
            for value in Set(tracks.map { Array(key($0.track).utf8) }).map({ String(decoding: $0, as: UTF8.self) })
                .sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                if let last, last.localizedStandardCompare(value) != .orderedSame { place += 1 }
                places[value] = place
                last = value
            }
            return number { places[key($0)].map(Double.init) }
        }
        let row: Order = { $0.row < $1.row ? .orderedAscending : $0.row > $1.row ? .orderedDescending : .orderedSame }
        let disc = number { $0.discNumber.map(Double.init) }, place = number { $0.trackNumber.map(Double.init) }
        let missing: Double = sort.ascending ? .infinity : -.infinity
        // First what the arrow turns around, then what always runs upwards.
        let turning: [Order], fixed: [Order]
        switch sort.field {
        case "title": (turning, fixed) = ([text(\.displayTitle)], [row])
        case "artist": (turning, fixed) = ([text(\.artistDisplay)], [row])
        case "albumArtist": (turning, fixed) = ([text(\.albumArtistDisplay)], [text(\.album), disc, place, row])
        case "genre": (turning, fixed) = ([text(\.genreDisplay)], [row])
        case "composer": (turning, fixed) = ([text(\.composerDisplay)], [text { $0.work ?? "" }, row])
        case "work": (turning, fixed) = ([text { $0.work ?? "" }], [row])
        case "year": (turning, fixed) = ([number { $0.year.map(Double.init) ?? missing }], [row])
        case "duration": (turning, fixed) = ([number(\.durationSeconds), row], [])
        case "format": (turning, fixed) = ([{ a, b in
            let a = a.track.format.rawValue, b = b.track.format.rawValue
            return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
        }, row], [])
        case "rating": (turning, fixed) = ([number { Double($0.rating) }, row], [])
        case "playCount": (turning, fixed) = ([number { Double($0.playCount) }, row], [])
        case "skipCount": (turning, fixed) = ([number { Double($0.skipCount) }], [row])
        case "dateAdded": (turning, fixed) = ([number { $0.dateAdded.timeIntervalSince1970 }, row], [])
        case "dateModified": (turning, fixed) = ([number { $0.dateModified.timeIntervalSince1970 }], [row])
        case "lastPlayed": (turning, fixed) = ([number { $0.lastPlayed?.timeIntervalSince1970 }, row], [])
        case "dynamicRange": (turning, fixed) = ([number { $0.dynamicRangeDR.map(Double.init) ?? missing }, row], [])
        case "filePath": (turning, fixed) = ([{ a, b in
            let a = Array(a.track.filePath.utf8), b = Array(b.track.filePath.utf8)
            return a == b ? .orderedSame : a.lexicographicallyPrecedes(b) ? .orderedAscending : .orderedDescending
        }, row], [])
        case "integrity": (turning, fixed) = ([], [row])
        case "bitrate": (turning, fixed) = ([number { Double($0.bitrateKbps) }], [row])
        case "trackNumber": (turning, fixed) = ([number { Double($0.discNumber ?? 1) }, number { Double($0.trackNumber ?? 999_999) }], [row])
        case let field where field.hasPrefix("virtual:"):
            let key = String(field.dropFirst("virtual:".count))
            (turning, fixed) = ([text { labels[$0.id]?[key] ?? "" }], [text(\.album), disc, place, row])
        default: (turning, fixed) = ([text(\.album)], [disc, place, row])
        }
        return tracks.sorted { a, b in
            for order in turning {
                let result = order(a, b)
                if result != .orderedSame { return result == (sort.ascending ? .orderedAscending : .orderedDescending) }
            }
            for order in fixed {
                let result = order(a, b)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return false
        }.map(\.track)
    }
}

private extension LibraryDatabase {
    /// Every song with its row number, read without any list.
    func tracksByRow() throws -> [(row: Int64, track: Track)] {
        let tracks = Dictionary(uniqueKeysWithValues: try fetchAllTracks().map { ($0.id, $0) })
        let statement = try prepare("SELECT rowid, id FROM tracks;")
        defer { sqlite3_finalize(statement) }
        var rows: [(Int64, Track)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let track = UUID(uuidString: Self.columnString(statement, 1)).flatMap({ tracks[$0] }) { rows.append((sqlite3_column_int64(statement, 0), track)) }
        }
        return rows
    }
}
