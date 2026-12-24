import XCTest
@testable import SonoKeepCore

/// Random songs and random searches: the database, the rows on screen, their count, the totals and a smart playlist
/// made from the search must agree with comparing song by song.
///
/// `SONOKEEP_SEARCH_ROUNDS` runs more rounds, and `SONOKEEP_SEARCH_START` starts from another round.
final class RandomSearchTests: XCTestCase {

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

    private static let words = [
        "Love", "Blue", "Night", "Café", "cafe\u{301}", "Über", "Straße", "O'Brien", "50% off", "under_score", "AC/DC", "夜に駆ける", "Группа", "👩‍👩‍👧 Family",
        "Beatles", "The", "Sigur Rós", "İstanbul", "a\"quote", "semi;colon", "back\\slash", "Live (2003)", "R&B", "No. 5", "-", "", "NOT", "Love love"
    ]

    private func song(_ index: Int, sources: [LibrarySource], random: inout Random) -> Track {
        func text(_ random: inout Random) -> String { (0...random.below(2)).map { _ in random.pick(Self.words) }.joined(separator: " ") }
        func list(_ random: inout Random) -> [String] { (0..<random.below(3)).map { _ in text(&random) }.filter { !$0.isEmpty } }
        func maybe<T>(_ value: T, _ random: inout Random) -> T? { random.chance(35) ? nil : value }
        var track = Track(filePath: "/disk/\(random.pick(Self.words).replacingOccurrences(of: "/", with: ":"))/\(index).x", format: random.pick(AudioFormat.allCases))
        track.sourceID = random.chance(20) ? nil : random.pick(sources).id
        track.isOffline = random.chance(10)
        track.isCorrupt = random.chance(10)
        track.fileSize = Int64(random.below(9_000_000))
        // Half a day away from every whole number of days, so a clock change cannot move a song over a limit.
        track.dateAdded = Date(timeIntervalSinceNow: -86_400 * (Double(index * 3) + 0.5))
        track.lastPlayed = maybe(Date(timeIntervalSinceNow: -86_400 * (Double(index * 4) + 0.5)), &random)
        track.codecName = random.chance(20) ? "" : track.format.displayName
        track.sampleRate = random.pick([0, 44_100, 48_000, 96_000, 2_822_400])
        track.bitDepth = random.pick([0, 1, 16, 24])
        track.bitrateKbps = random.below(1_500)
        track.durationSeconds = Double(random.below(900)) + random.pick([0, 0.5, 0.333])
        track.isLossless = random.chance(40)
        track.isHiRes = random.chance(20)
        if random.chance(10) {
            track.cueSheetPath = "/disk/\(index).cue"
            track.cueTrackNumber = 1 + random.below(9)
            track.cueStartSeconds = Double(random.below(100))
            track.cueEndSeconds = maybe(Double(random.below(400)), &random)
        }
        track.replayGainTrackDb = maybe(Double(random.below(20)) - 12, &random)
        track.replayGainAlbumDb = maybe(-3.5, &random)
        track.dynamicRangeDR = maybe(random.below(20), &random)
        track.artworkHash = maybe("hash\(index)", &random)
        track.hasFrontCover = random.chance(40)
        track.hasBackCover = random.chance(20)
        track.hasBooklet = random.chance(20)
        track.lyricsPlain = random.pick([nil, "", " ", "\n\t", "words of the song"])
        track.lyricsSyncedLRC = random.pick([nil, nil, "", "[00:01.00]words"])
        track.title = text(&random)
        track.artists = list(&random)
        track.album = text(&random)
        track.albumArtists = list(&random)
        track.genres = list(&random)
        track.trackNumber = maybe(random.below(30), &random)
        track.discNumber = maybe(random.below(4), &random)
        track.year = maybe(1950 + random.below(80), &random)
        track.originalYear = maybe(1950 + random.below(80), &random)
        track.comment = maybe(text(&random), &random)
        track.grouping = maybe(text(&random), &random)
        track.recordLabel = maybe(text(&random), &random)
        track.bpm = maybe(60 + random.below(120), &random)
        track.isCompilation = random.chance(20)
        track.composers = list(&random)
        track.work = maybe(text(&random), &random)
        track.movement = maybe(text(&random), &random)
        track.conductors = list(&random)
        track.performers = list(&random)
        track.orchestra = maybe(text(&random), &random)
        track.moods = list(&random)
        track.styles = list(&random)
        if random.chance(40) { track.customFields = [random.pick(["Edition", "MY FIELD"]): list(&random) + ["7"]] }
        track.rating = random.below(11) * 10
        track.playCount = random.below(4)
        track.skipCount = random.below(3)
        track.isLoved = random.chance(30)
        track.spectralVerdict = random.pick([nil] + SpectralVerdict.allCases.map { $0.rawValue })
        return track
    }

    private func number(_ field: String, _ random: inout Random) -> String {
        func value(_ random: inout Random) -> String {
            switch field {
            case "year", "originalyear": return "\(1950 + random.below(80))"
            case "decade": return "\(1950 + random.below(8) * 10)s"
            case "rating": return "\(random.below(6))"
            case "bitrate": return "\(random.below(1_500))"
            case "samplerate": return random.pick(["44100", "48000", "96000", "44.1", "0"])
            case "bitdepth": return random.pick(["16", "24", "1", "0"])
            case "bpm": return "\(60 + random.below(120))"
            case "duration": return random.pick(["180", "3:00", "0", "\(random.below(900))"])
            case "dr": return "\(random.below(20))"
            default: return "\(random.below(4))"
            }
        }
        switch random.below(7) {
        case 0: return "\(field):>\(value(&random))"
        case 1: return "\(field):>=\(value(&random))"
        case 2: return "\(field):<\(value(&random))"
        case 3: return "\(field):<=\(value(&random))"
        case 4: return "\(field):!=\(value(&random))"
        case 5: return "\(field):\(value(&random))-\(value(&random))"
        default: return "\(field):\(value(&random))"
        }
    }

    /// Terms with one exact meaning.
    private func exactTerm(_ random: inout Random) -> String {
        switch random.below(6) {
        case 5: return random.pick(["played:never", "played:any", "played:<30d", "played:>30d", "added:<400d", "added:>400d", "played:<900d", "played:>900d"])
        case 0, 1: return number(random.pick(["year", "originalyear", "decade", "rating", "plays", "skips", "bitrate", "samplerate", "bitdepth", "bpm", "duration", "dr"]), &random)
        case 2: return random.pick(["hires", "lossless", "offline", "corrupt", "loved", "compilation", "cue"]) + ":" + random.pick(["yes", "no", "true", "0"])
        case 3: return "has:" + random.pick(["artwork", "lyrics", "replaygain", "frontcover", "backcover", "booklet"])
        default: return "format:" + random.pick(AudioFormat.allCases.map(\.rawValue) + ["lossless", "lossy", "dsd", "m4a", "vorbis"])
        }
    }

    private func textTerm(_ random: inout Random) -> String {
        var word = random.pick(Self.words)
        if word.count > 3, random.chance(40) { word = String(word.dropFirst(random.below(2)).prefix(2 + random.below(4))) }
        if random.chance(30) { word = random.chance(50) ? word.uppercased() : word.lowercased() }
        let isPlain = !word.contains(where: { $0.isWhitespace || "\"();\\".contains($0) }) && !word.isEmpty && word != "-" && word.uppercased() != "NOT"
        let quoted = isPlain && random.chance(70) ? word : "\"\(word.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: ""))\""
        let field = random.pick(["", "", "", "title:", "artist:", "album:", "albumartist:", "genre:", "composer:", "work:", "movement:", "conductor:", "performer:",
                                 "orchestra:", "comment:", "grouping:", "label:", "mood:", "style:", "path:", "source:"])
        return field + quoted
    }

    private func query(_ random: inout Random, exactOnly: Bool, depth: Int = 0) -> String {
        var parts: [String] = []
        for _ in 0...random.below(3) {
            var part = exactOnly || random.chance(35) ? exactTerm(&random) : textTerm(&random)
            if depth < 2, random.chance(12) { part = "(" + query(&random, exactOnly: exactOnly, depth: depth + 1) + ")" }
            if random.chance(20) { part = "-" + part }
            parts.append(part)
        }
        return parts.joined(separator: random.chance(30) ? " OR " : " ")
    }

    func testEverySearchFindsTheSameSongsInEveryWay() async throws {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_SEARCH_START"].flatMap(Int.init) ?? 0
        let count = environment["SONOKEEP_SEARCH_ROUNDS"].flatMap(Int.init) ?? 400
        var random = Random(start)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRandomSearch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try LibraryDatabase(url: folder.appendingPathComponent("search.sqlite"))
        let sources = [LibrarySource(name: "Blue disk", rootPath: "/disk", watchEnabled: false), LibrarySource(name: "NAS", rootPath: "/nas", watchEnabled: false)]
        for source in sources { try await db.upsertSource(source) }
        let tracks = (0..<400).map { song($0, sources: sources, random: &random) }
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 50, maxCachedPages: 20)
        // As the database gives them back: this is what lists are made of.
        let stored = try await db.fetchAllTracks()
        XCTAssertEqual(stored.count, tracks.count)
        let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        let sorts = ["title", "artist", "album", "year", "rating", "duration", "bitrate", "dateAdded", "integrity", "composer"]

        var problems: [String: String] = [:]
        func report(_ kind: String, _ detail: String) { if problems[kind] == nil { problems[kind] = detail } }

        for round in start..<(start + count) {
            var random = Random(round &+ 77_777)
            let exactOnly = round % 2 == 0
            let text = query(&random, exactOnly: exactOnly)
            let source = random.chance(30) ? random.pick(sources).id : nil
            let parsed = SearchQueryParser.parse(text)
            let expected = Set(stored.filter { track in
                (source == nil || track.sourceID == source)
                    && parsed.matches(track: track, sourceName: track.sourceID.flatMap { names[$0] })
            }.map(\.id))

            let found = try await db.searchTrackIDs(query: parsed, sourceID: source)
            let tracksFound = try await db.searchTracks(parsedQuery: parsed, sourceID: source)
            if Set(tracksFound.map(\.id)) != found || tracksFound.count != found.count {
                report("two searches differ", "“\(text)”: \(tracksFound.count) songs, \(found.count) numbers")
            }
            let sort = TrackSortSpec(field: random.pick(sorts), ascending: random.chance(50))
            let rows = try await store.fetchPage(offset: 0, limit: 1_000, sort: sort, query: text, sourceID: source).map(\.id)
            let number = try await store.count(matching: text, sourceID: source)
            let queue = try await store.orderedTrackIDs(query: text, sourceID: source, sort: sort, onlineOnly: false)
            let totals = try await store.scopeAggregateStats(query: text, sourceID: source)
            if rows.count != number || totals.count != number { report("count", "“\(text)”: \(rows.count) rows, count \(number), totals \(totals.count)") }
            if rows != queue { report("queue order", "“\(text)” by \(sort.field)") }

            if exactOnly {
                for (kind, ids) in [("search", found), ("rows", Set(rows))] where ids != expected {
                    let wrong = ids.subtracting(expected).count, missing = expected.subtracting(ids).count
                    let example = stored.first { ids.symmetricDifference(expected).contains($0.id) }
                    report("exact \(kind) \(text.prefix { $0 != ":" })", "round \(round) “\(text)”: \(missing) missing, \(wrong) too many, such as year \(example?.year.debugDescription ?? ""), \(example?.format.rawValue ?? "") \(example?.codecName ?? ""), \(example?.durationSeconds ?? 0) s")
                }
                // The rules of a smart playlist have no word for these, so a playlist can only come close.
                if ["has:frontcover", "has:backcover", "has:booklet", "cue:"].contains(where: text.contains) { continue }
                var playlist = parsed.toSmartPlaylist(name: "Search")
                playlist.excludeOffline = false
                let listed = Set(SmartPlaylistEvaluator().evaluate(playlist, tracks: stored, sourceNames: names).map(\.id))
                let everywhere = Set(stored.filter { parsed.matches(track: $0, sourceName: $0.sourceID.flatMap { names[$0] }) }.map(\.id))
                if listed != everywhere {
                    let example = stored.first { listed.symmetricDifference(everywhere).contains($0.id) }
                    report("smart playlist \(text.prefix { $0 != ":" })", "round \(round) “\(text)”: \(listed.count) instead of \(everywhere.count), such as offline \(example?.isOffline ?? false), year \(example?.year.debugDescription ?? ""), \(example?.format.rawValue ?? ""), rating \(example?.rating ?? 0), \(example?.effectiveDurationSeconds ?? 0) s")
                }
            } else if !text.contains("-"), !text.contains("NOT") {
                // Plain words list songs with words that begin that way first, and look inside words when there are none.
                if expected.isEmpty != found.isEmpty { report("words", "round \(round) “\(text)”: found \(found.count), song by song \(expected.count)") }
                if !found.isSubset(of: expected) { report("words too many", "round \(round) “\(text)”: \(found.subtracting(expected).count) do not match") }
                if Set(rows) != found { report("rows for words", "round \(round) “\(text)”: \(rows.count) rows, search finds \(found.count)") }
            } else if found != expected, parsed.ftsMatchQuery() == nil {
                report("not", "round \(round) “\(text)”: found \(found.count), song by song \(expected.count)")
            }
        }
        await db.close()
        XCTAssertTrue(problems.isEmpty, problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: " ¦ "))
    }

    /// The word index knows only letters and digits. The list must still compare signs and spaces, like every other search.
    func testTheListComparesSignsInASearch() async throws {
        let db = try LibraryDatabase.inMemory()
        try await db.upsertTracks(["AC/DC Live", "Café", "Love-Blue", "Love Blue", "Blue"].enumerated().map { index, album in
            var track = Track(filePath: "/disk/\(index).x", format: .flac)
            track.title = "Song \(index)"
            track.album = album
            return track
        })
        let store = VirtualizedTrackStore(database: db, pageSize: 50, maxCachedPages: 2)
        for (query, albums) in [("album:C/", ["AC/DC Live"]), ("album:\"Love Blue\"", ["Love Blue"]), ("love-blue", ["Love-Blue"]), ("album:caf", ["Café"]), ("album:\"Love \"", ["Love Blue"])] {
            let rows = try await store.fetchPage(offset: 0, limit: 10, sort: TrackSortSpec(), query: query, sourceID: nil)
            XCTAssertEqual(rows.map(\.album), albums, query)
        }
        await db.close()
    }

    /// Searches for text read only a few columns of each song. They must answer like the whole song, whatever the signs.
    /// "Not" keeps the word index out of it, so every song is compared.
    func testTextSearchesAnswerLikeWholeSongs() async throws {
        var random = Random(11)
        let strange = Self.words + ["one; two", " b", "tab\there", "line\nbreak", "ﬁne", "ＦＵＬＬ", "\u{212A}elvin", "か\u{3099}", "ガ", "한국어", "نص", "a\u{200D}b", "a\u{00AD}b",
                                    "\u{301}", "[\"]", "{}", "\",\"", "œuvre", "½", "\\u0041", "'", "~", "\u{7F}"]
        func text(_ random: inout Random) -> String {
            (0...random.below(2)).map { _ in random.pick(strange) }.joined(separator: random.pick([" ", "", "; "]))
        }
        func list(_ random: inout Random) -> [String] { (0..<random.below(4)).map { _ in text(&random) } }
        let db = try LibraryDatabase.inMemory()
        let sources = ["Blue Dïsk", "NAS; two"].map { LibrarySource(name: $0, rootPath: "/\($0)", watchEnabled: false) }
        for source in sources { try await db.upsertSource(source) }
        try await db.upsertTracks((0..<80).map { index in
            var track = song(index, sources: sources, random: &random)
            track.title = random.chance(25) ? "" : text(&random)
            track.artists = list(&random)
            track.albumArtists = list(&random)
            track.performers = list(&random)
            track.comment = text(&random)
            track.customFields = [text(&random): list(&random)]
            return track
        })
        let stored = try await db.fetchAllTracks()
        let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        let fields: [SearchField] = [.title, .artist, .album, .albumArtist, .genre, .composer, .work, .movement, .conductor, .performer, .orchestra,
                                     .path, .label, .comment, .grouping, .mood, .style, .source, .format]
        for _ in 0..<110 {
            func term(_ random: inout Random) -> SearchExpression {
                var word = text(&random)
                if random.chance(50) { word = String(word.dropFirst(random.below(3)).prefix(1 + random.below(4))) }
                if random.chance(30) { word = word.uppercased() }
                if random.chance(10) { return .term(.boolField(.loved, true)) }
                return .term(random.chance(50) ? .freeText(word, isPhrase: false) : .textField(random.pick(fields), .contains(word)))
            }
            let terms = (0...random.below(2)).map { _ in term(&random) }
            let query = SearchQuery(rawQuery: "", root: .not(random.chance(50) ? .and(terms) : .or(terms)))
            let expected = Set(stored.filter { query.matches(track: $0, sourceName: $0.sourceID.flatMap { names[$0] }) }.map(\.id))
            let found = try await db.searchTrackIDs(query: query)
            let songs = try await db.searchTracks(parsedQuery: query)
            XCTAssertEqual(found, expected, "\(query)")
            XCTAssertEqual(Set(songs.map(\.id)), expected, "\(query)")
        }
        await db.close()
    }
}
