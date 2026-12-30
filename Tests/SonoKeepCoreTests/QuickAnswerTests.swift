import SQLite3
import XCTest
@testable import SonoKeepCore

private extension LibraryDatabase {
    /// -1, 0 or 1, as the sorted columns of the database see two texts.
    func order(of left: String, and right: String) throws -> Int {
        let statement = try prepare("SELECT (?1 > ?2 COLLATE MAC_LOCALIZED) - (?1 < ?2 COLLATE MAC_LOCALIZED);")
        defer { sqlite3_finalize(statement) }
        Self.bindText(statement, 1, left)
        Self.bindText(statement, 2, right)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw CancellationError() }
        return Self.columnInt(statement, 0)
    }
}

/// The quick ways through large libraries have to give exactly the answers of the slow, plain way.
final class QuickAnswerTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private let pieces = ["a", "A", "b", "B", "ab", "Ba", "z", " ", "  ", ";", "\"", "\\", "%", "_", "`", "^", "~", "1", "10", "2", "-",
                          "é", "e\u{301}", "E", "e", "ß", "ss", "ﬁ", "fi", "İ", "i", "ø", "o", "夜", "東京", "Б", "б", "\n", "\t", "\r\n", "\u{7F}"]

    private func text(_ dice: inout Dice, _ length: ClosedRange<Int>, plainOnly: Bool = false) -> String {
        let choice = plainOnly ? Array(pieces.prefix(21)) : pieces
        return (0..<Int.random(in: length, using: &dice)).map { _ in choice.randomElement(using: &dice)! }.joined()
    }

    /// Without the few letters whose order Foundation itself contradicts ("ß\\" < "ß1" < "ss10" < "ß\\").
    private func name(_ dice: inout Dice, _ length: ClosedRange<Int>) -> String {
        text(&dice, length).filter { !["ß", "ﬁ", "İ"].contains($0) }
    }

    private func songs(_ count: Int, _ dice: inout Dice) -> [Track] {
        (0..<count).map { index in
            var track = Track(filePath: "/Music/Artist \(Int.random(in: 0..<6, using: &dice))/Folder \(index % 9)/\(index).flac")
            track.title = Int.random(in: 0..<8, using: &dice) == 0 ? "" : name(&dice, 1...5)
            track.album = name(&dice, 0...2)
            track.artists = (0..<Int.random(in: 0...2, using: &dice)).map { _ in name(&dice, 1...3) }
            track.albumArtists = Bool.random(using: &dice) ? [name(&dice, 1...2)] : []
            track.sortArtist = Int.random(in: 0..<4, using: &dice) == 0 ? name(&dice, 0...2) : nil
            track.trackNumber = Bool.random(using: &dice) ? Int.random(in: 1...3, using: &dice) : nil
            track.discNumber = Bool.random(using: &dice) ? Int.random(in: 1...2, using: &dice) : nil
            track.year = Bool.random(using: &dice) ? Int.random(in: 1990...1993, using: &dice) : nil
            track.rating = Int.random(in: 0...3, using: &dice) * 20
            track.isOffline = Int.random(in: 0..<6, using: &dice) == 0
            return track
        }
    }

    func testPlainTextAnswersLikeFoundation() {
        var dice = Dice(state: 1)
        for _ in 0..<10_000 {
            let plain = Bool.random(using: &dice)
            let long = text(&dice, 0...6, plainOnly: plain), short = text(&dice, 0...2, plainOnly: plain)
            if let found = PlainText.contains(long, short) {
                XCTAssertEqual(found, long.range(of: short, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                               "\(long.debugDescription) \(short.debugDescription)")
            }
            if let same = PlainText.equals(long, short) {
                XCTAssertEqual(same, long.compare(short, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame)
            }
            XCTAssertEqual(PlainText.isBlank(long), long.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let words = long.precomposedStringWithCanonicalMapping.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            XCTAssertEqual(AlbumGrouper.cleanDisplayString(long), words.joined(separator: " "))
            XCTAssertEqual(AlbumGrouper.normalizeGroupingToken(long), words.joined(separator: " ").lowercased())
        }
    }

    /// Identifiers and lists are read straight from the database's memory, with the answers of Foundation.
    func testIdentifiersAndListsAreReadLikeFoundationReadsThem() throws {
        var dice = Dice(state: 7)
        for _ in 0..<3_000 {
            let id = UUID(uuid: withUnsafeBytes(of: (dice.next(), dice.next())) { $0.load(as: uuid_t.self) })
            var written = Bool.random(using: &dice) ? id.uuidString : id.uuidString.lowercased()
            if Bool.random(using: &dice) {
                let place = written.index(written.startIndex, offsetBy: Int.random(in: 0..<36, using: &dice))
                switch Int.random(in: 0..<4, using: &dice) {
                case 0: written.remove(at: place)
                case 1: written.insert(contentsOf: ["-", "0", " "].randomElement(using: &dice)!, at: place)
                case 2: written = String(written[..<place])
                default: written.replaceSubrange(place...place, with: ["g", "-", "é", "7"].randomElement(using: &dice)!)
                }
            }
            let quick = written.withCString { $0.withMemoryRebound(to: UInt8.self, capacity: written.utf8.count + 1, LibraryDatabase.plainUUID) }
            XCTAssertEqual(quick ?? UUID(uuidString: written), UUID(uuidString: written), written)
            if written == id.uuidString { XCTAssertEqual(quick, id) }

            let texts = (0..<Int.random(in: 0...3, using: &dice)).map { _ in text(&dice, 0...4) }
            XCTAssertEqual(LibraryDatabase.decodeStringArray(LibraryDatabase.encodeStringArray(texts)).map { Array($0.utf8) }, texts.map { Array($0.utf8) })
            let foundation = String(decoding: try JSONSerialization.data(withJSONObject: texts), as: UTF8.self)
            XCTAssertEqual(LibraryDatabase.decodeStringArray(foundation).map { Array($0.utf8) }, texts.map { Array($0.utf8) }, foundation)
            let damaged = String(foundation.unicodeScalars.filter { _ in Int.random(in: 0..<9, using: &dice) > 0 }.map(Character.init))
            if let list = try? JSONSerialization.jsonObject(with: Data(damaged.utf8)) as? [String] {
                XCTAssertEqual(LibraryDatabase.decodeStringArray(damaged).map { Array($0.utf8) }, list.map { Array($0.utf8) }, damaged)
            }
        }
    }

    /// The database compares texts itself where it can.
    func testTheDatabaseComparesTextsLikeFoundation() async throws {
        var dice = Dice(state: 8)
        var tests = (0..<2_000).map { _ in (Bool.random(using: &dice) ? "" : text(&dice, 0...3), Bool.random(using: &dice) ? "" : text(&dice, 0...3)) }
        // Signs that follow a letter and belong to it.
        tests += ["a\u{301}", "7\u{20E3}", "Z\u{200D}", "x\u{0}"].flatMap { [($0, ""), ("", $0)] }
        let db = try LibraryDatabase.inMemory()
        for (left, right) in tests {
            let expected = left.utf8.elementsEqual(right.utf8) ? 0 : left.localizedStandardCompare(right).rawValue
            let found = try await db.order(of: left, and: right)
            XCTAssertEqual(found, expected, "\(left.debugDescription) \(right.debugDescription)")
        }
        await db.close()
    }

    func testSmartPlaylistsKeepTheirOrder() {
        var dice = Dice(state: 3)
        let library = songs(400, &dice)
        func name(_ track: Track, _ field: SmartSortField) -> String? {
            func pick(_ sort: String?, _ shown: String) -> String {
                let sort = sort?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return sort.isEmpty ? shown : sort
            }
            switch field {
            case .title: return pick(track.sortTitle, track.displayTitle)
            case .artist: return pick(track.sortArtist, track.artistDisplay)
            case .album: return pick(track.sortAlbum, track.album)
            case .albumArtist: return pick(track.sortAlbumArtist, track.albumArtistDisplay)
            default: return nil
            }
        }
        for field in [SmartSortField.title, .artist, .album, .albumArtist, .year, .rating] {
            for ascending in [true, false] {
                let expected = library.sorted { a, b in
                    let main: ComparisonResult
                    if let left = name(a, field), let right = name(b, field) {
                        main = left.localizedStandardCompare(right)
                    } else {
                        let left = field == .year ? a.year ?? 0 : a.rating, right = field == .year ? b.year ?? 0 : b.rating
                        main = left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
                    }
                    if main != .orderedSame { return main == (ascending ? .orderedAscending : .orderedDescending) }
                    let album = a.album.localizedStandardCompare(b.album)
                    if album != .orderedSame { return album == .orderedAscending }
                    if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
                    if (a.trackNumber ?? .max) != (b.trackNumber ?? .max) { return (a.trackNumber ?? .max) < (b.trackNumber ?? .max) }
                    let title = a.displayTitle.localizedStandardCompare(b.displayTitle)
                    if title != .orderedSame { return title == .orderedAscending }
                    return a.id.uuidString < b.id.uuidString
                }
                let playlist = SmartPlaylist(name: "All", sortBy: field, sortAscending: ascending)
                XCTAssertEqual(SmartPlaylistEvaluator().evaluate(playlist, tracks: library).map(\.id), expected.map(\.id), "\(field) \(ascending)")
            }
        }
    }

    func testTheSongListKeepsItsOrderForEveryColumn() {
        var dice = Dice(state: 5)
        let library = songs(400, &dice)
        typealias Order = (Track, Track) -> ComparisonResult
        func text(_ key: @escaping (Track) -> String) -> Order { { key($0).localizedStandardCompare(key($1)) } }
        func number(_ key: @escaping (Track) -> Int) -> Order {
            { key($0) < key($1) ? .orderedAscending : key($0) > key($1) ? .orderedDescending : .orderedSame }
        }
        func inOrder(_ orders: [Order]) -> Order {
            { a, b in orders.lazy.map { $0(a, b) }.first { $0 != .orderedSame } ?? .orderedSame }
        }
        let inAlbum = inOrder([number { $0.discNumber ?? 1 }, number { $0.trackNumber ?? 0 }])
        let albums = inOrder([text { $0.sortAlbum ?? $0.album }, inAlbum])
        // Songs with the same value keep this order in both directions.
        let inside: [String: Order] = ["album": inAlbum, "albumArtist": albums, "virtual:unknown": albums]
        let columns: [String: Order] = [
            "title": text { $0.sortTitle ?? $0.displayTitle },
            "artist": text { $0.sortArtist.flatMap { $0.isEmpty ? nil : $0 } ?? $0.artistDisplay },
            "albumArtist": text { $0.albumArtistDisplay },
            "album": text { $0.sortAlbum ?? $0.album },
            "trackNumber": inOrder([number { $0.discNumber ?? 1 }, number { $0.trackNumber ?? 999_999 }]),
            "rating": number { $0.rating },
            "virtual:unknown": { _, _ in .orderedSame },
        ]
        for (column, order) in columns {
            for ascending in [true, false] {
                let expected = library.sorted { a, b in
                    let result = order(a, b)
                    if result != .orderedSame { return result == (ascending ? .orderedAscending : .orderedDescending) }
                    let next = inside[column]?(a, b) ?? .orderedSame
                    if next != .orderedSame { return next == .orderedAscending }
                    return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
                }
                XCTAssertEqual(TrackListSorter.sorted(library, by: column, ascending: ascending).map(\.id), expected.map(\.id), "\(column) \(ascending)")
            }
        }
    }

    /// Before a large library is read whole, the column browser asks the database. It has to list what the songs show afterwards,
    /// or a value picked there finds nothing.
    func testTheColumnBrowserListsWhatTheSongsShow() async throws {
        var dice = Dice(state: 6)
        var library = songs(300, &dice)
        for index in library.indices {
            library[index].genres = (0..<Int.random(in: 0...2, using: &dice)).map { _ in ["Rock", "rock", "Jazz", " Pop", "Track 10", "Track 9"].randomElement(using: &dice)! }
            library[index].format = [.mp3, .flac, .dsf, .dff, .wavpack].randomElement(using: &dice)!
            library[index].isLossless = Bool.random(using: &dice)
            library[index].sampleRate = Bool.random(using: &dice) ? 96_000 : 44_100
            library[index].isCompilation = index % 9 == 0
            library[index].artworkHash = index % 3 == 0 ? "cover \(index)" : nil
            if index % 7 == 0 { library[index].composers = ["Bach", "Berg"] }
            if index % 8 == 0 { (library[index].work, library[index].conductors, library[index].recordLabel) = ("Suite", ["Abbado"], "Decca") }
            if index % 10 == 0 { (library[index].artists, library[index].albumArtists, library[index].album, library[index].isCompilation) = ([], [], "", false) }
        }
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(library)
        let fields: [(BrowserPaneField, (Track) -> [String])] = [
            // Songs without a value have a row of their own. In a large library it was not there until something else was picked.
            (.genre, { $0.genres.isEmpty ? ["(No Genre)"] : $0.genres }),
            (.albumArtist, { [$0.albumArtistDisplay.isEmpty ? "(Unknown Artist)" : $0.albumArtistDisplay] }),
            (.artist, { $0.artists.isEmpty ? ["(Unknown Artist)"] : $0.artists }), (.album, { [$0.album.isEmpty ? "(No Album)" : $0.album] }),
            (.composer, { $0.composers.isEmpty ? ["(No Composer)"] : $0.composers }), (.work, { [$0.work ?? "(No Work)"] }),
            (.conductor, { $0.conductors.isEmpty ? ["(No Conductor)"] : $0.conductors }), (.recordLabel, { [$0.recordLabel ?? "(No Label)"] }),
            (.source, { _ in ["(Unassigned)"] }),
            (.year, { [$0.year.map(String.init) ?? "(Unknown Year)"] }), (.format, { [$0.format.displayName] }),
            (.decade, { [VirtualTagEngine.shared.evaluate(definition: VirtualTagDefinition.builtIns.first { $0.key == "decade" }!, for: $0)] }),
            (.hiRes, { [$0.computedIsHiRes ? "Hi-Res" : $0.isLossless ? "CD Lossless" : "Lossy"] })
        ]
        let lists = try await db.fetchDistinctBrowserFacets(fields: fields.map(\.0), sourceID: nil)
        let covers = try await db.fetchFacetRepresentativeArtwork(fields: fields.map(\.0), sourceID: nil)
        for (index, (field, values)) in fields.enumerated() {
            var shown = Set(library.flatMap(values).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            if field == .genre { shown.remove("rock") }
            XCTAssertEqual(Set(lists[index]), shown, "\(field)")
            XCTAssertEqual(lists[index].count, shown.count, "\(field) names a value twice")
            for (first, second) in zip(lists[index], lists[index].dropFirst()) {
                XCTAssertNotEqual(first.localizedStandardCompare(second), .orderedDescending, "\(field): \(first) before \(second)")
            }
            if [.genre, .albumArtist, .artist, .album].contains(field) {
                XCTAssertEqual(shown.filter { covers[index][$0] == nil && !$0.hasPrefix("(") }, [], "\(field) without a cover")
            }
        }
        await db.close()
    }

    /// Many artists have an album of the same name from the same year. Reading the page in parts must not lose or repeat one.
    func testAlbumPagesPutTogetherAreTheWholeList() async throws {
        var dice = Dice(state: 9)
        let library = (0..<400).map { index in
            var track = Track(filePath: "/Music/\(index).flac", format: .flac, durationSeconds: 100, title: "Song \(index)", album: ["Greatest Hits", "greatest hits", "Live"].randomElement(using: &dice)!)
            track.albumArtists = ["Artist \(Int.random(in: 0..<90, using: &dice))"]
            track.year = Bool.random(using: &dice) ? 1999 : nil
            track.dateAdded = Date(timeIntervalSince1970: 1_000_000)
            return track
        }
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(library)
        for sort in AlbumSortOrder.allCases {
            let whole = try await db.fetchAlbumSummaries(sort: sort).map(\.id)
            var parts: [String] = []
            for start in stride(from: 0, to: whole.count, by: 17) { parts += try await db.fetchAlbumSummaries(sort: sort, limit: 17, offset: start).map(\.id) }
            XCTAssertEqual(Set(parts).count, whole.count, "\(sort) loses or repeats albums")
            XCTAssertEqual(parts, whole, "\(sort)")
        }
        let songs = Dictionary(grouping: library) { "\($0.albumArtistDisplay.lowercased())|\($0.album.lowercased())" }
        for row in try await db.fetchAlbumSummaries() {
            let found = try await db.fetchTracksForAlbum(album: row.album, albumArtist: row.albumArtist)
            XCTAssertEqual(Set(found.map(\.id)), Set(songs[row.id]?.map(\.id) ?? []), row.id)
            XCTAssertEqual(row.trackCount, found.count, row.id)
        }
        await db.close()
    }

    func testFolderTreeCountsEverySong() {
        var dice = Dice(state: 4)
        let library = songs(600, &dice)
        let tree = LibraryDatabase.buildFolderTree(from: library, sources: [LibrarySource(name: "Music", rootPath: "/Music")])
        XCTAssertEqual(tree.map(\.trackCount), [600])
        func check(_ node: FolderTreeNode) {
            let inside = library.filter { $0.filePath.hasPrefix(node.path + "/") }
            XCTAssertEqual(node.trackCount, inside.count, node.path)
            XCTAssertEqual(node.isOffline, inside.allSatisfy(\.isOffline), node.path)
            node.children.forEach(check)
        }
        tree.forEach(check)
    }
}
