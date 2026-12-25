import XCTest
@testable import SonoKeepCore

/// A search saved as a smart playlist has to list the songs it was saved with, and a limit has to cut the list where a
/// plain count says so.
///
/// `SONOKEEP_PLAYLISTS_ROUNDS` runs more rounds, `SONOKEEP_PLAYLISTS_START` starts from another round.
final class RandomSmartPlaylistTests: XCTestCase {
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

    private static let words = ["Love", "Blue", "Café", "cafe\u{301}", "Über", "Straße", "O'Brien", "50% off", "under_score", "AC/DC", "夜に駆ける",
                                "Группа", "İstanbul", "a\"quote", "back\\slash", "Live (2003)", "R&B", "No. 5", "-", "The Night", "7", "17", "70"]
    private static let sources = [LibrarySource(name: "Blue disk", rootPath: "/disk"), LibrarySource(name: "Über NAS", rootPath: "/nas")]
    private static let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })

    private func rounds(_ usual: Int) -> Range<Int> {
        let environment = ProcessInfo.processInfo.environment
        let start = environment["SONOKEEP_PLAYLISTS_START"].flatMap(Int.init) ?? 0
        return start..<(start + (environment["SONOKEEP_PLAYLISTS_ROUNDS"].flatMap(Int.init) ?? usual))
    }

    private func song(_ index: Int, _ random: inout Random) -> Track {
        func text(_ random: inout Random) -> String { (0...random.below(2)).map { _ in random.pick(Self.words) }.joined(separator: " ") }
        func list(_ random: inout Random) -> [String] { (0..<random.below(3)).map { _ in text(&random) } }
        func maybe<T>(_ value: T, _ random: inout Random) -> T? { random.chance(35) ? nil : value }
        var track = Track(filePath: "/disk/\(random.pick(["Blue", "Rock"]))/\(random.pick(["Love song", "Track"])) \(index).x", format: random.pick(AudioFormat.allCases))
        track.sourceID = maybe(random.pick(Self.sources).id, &random)
        track.title = random.chance(20) ? "" : text(&random)
        (track.artists, track.albumArtists, track.genres, track.composers) = (list(&random), list(&random), list(&random), list(&random))
        (track.conductors, track.performers, track.moods, track.styles) = (list(&random), list(&random), list(&random), list(&random))
        track.album = random.chance(10) ? "" : random.pick(Self.words)
        (track.work, track.movement, track.comment) = (maybe(text(&random), &random), maybe(text(&random), &random), maybe(text(&random), &random))
        (track.grouping, track.recordLabel, track.orchestra) = (maybe(text(&random), &random), maybe(text(&random), &random), maybe(text(&random), &random))
        // Only numbers are compared with numbers: "Live" is after "7" in a rule, and is no number in a search.
        if random.chance(40) { track.customFields["Edition"] = (0...random.below(2)).map { _ in random.pick(["7", "17", "Live", "Café", ""]) } }
        if random.chance(60) { track.customFields["Mix"] = (0...random.below(2)).map { _ in random.pick(["7", "17", "7.0", "20", ""]) } }
        track.codecName = random.chance(20) ? "" : track.format.displayName
        track.isLossless = track.format.isLossless || random.chance(10)
        track.sampleRate = random.pick([44_100, 48_000, 96_000, 2_822_400])
        track.bitDepth = random.pick([0, 1, 16, 24])
        track.year = maybe(1960 + random.below(60), &random)
        track.rating = random.below(6) * 20
        track.playCount = random.below(4)
        track.isLoved = random.chance(40)
        track.isOffline = random.chance(10)
        track.lyricsPlain = random.pick([nil, "", " ", "words"])
        track.fileSize = Int64(random.below(3_000_000))
        track.durationSeconds = Double(random.below(200))
        track.discNumber = maybe(1 + random.below(2), &random)
        track.trackNumber = maybe(1 + random.below(9), &random)
        track.dateAdded = Date(timeIntervalSince1970: Double(random.below(9)) * 86_400)
        return track
    }

    private func term(_ random: inout Random) -> String {
        var word = random.pick(Self.words).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: "")
        if word.count > 3, random.chance(40) { word = String(word.dropFirst(random.below(2)).prefix(2 + random.below(4))) }
        if random.chance(30) { word = word.uppercased() }
        switch random.below(8) {
        case 0: return random.pick(["", "title:", "artist:", "album:", "comment:"]) + random.pick(["/lo.e/", "/blue.*night/", "/^the/", "/5$/", "/[0-9]+/"])
        case 1:
            if random.chance(40) { return "custom:edition:" + random.pick(["7", "live", "\"\(word)\""]) }
            return "custom:\(random.pick(["mix", "None"])):" + random.pick(["7", ">7", "<=17", "!=7", "5-18"])
        case 2: return "virtual:" + random.pick(["decade:1970s", "decade:197", "hi_res:lossy", "mine:7", "mine:>40", "mine:!=60", "mine:20-60"])
        case 3: return "format:" + random.pick(["flac", "dsd", "mp3", "lossless", "lossy", "opus", "aac"])
        default:
            let field = random.pick(["", "", "", "title:", "artist:", "album:", "albumartist:", "genre:", "composer:", "work:", "movement:", "conductor:",
                                     "performer:", "comment:", "grouping:", "label:", "mood:", "style:", "path:", "source:"])
            return field + "\"\(word)\""
        }
    }

    func testASavedSearchListsTheSameSongs() {
        var problems: [String: String] = [:]
        let tags = VirtualTagDefinition.builtIns + [VirtualTagDefinition(key: "mine", displayName: "Mine", expression: "if(rating > 0, rating, \"\")")]
        for round in rounds(12) {
            var random = Random(round)
            let tracks = (0..<60).map { song($0, &random) }
            let labels = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, VirtualTagEngine.shared.evaluateAll(definitions: tags, for: $0)) })
            for _ in 0..<12 {
                let isSingle = random.chance(50)
                let terms = (0...(isSingle ? 0 : 1 + random.below(2))).map { _ in (random.chance(30) ? "-" : "") + term(&random) }
                let text = terms.joined(separator: random.chance(40) ? " OR " : " ")
                let search = SearchQueryParser.parse(text)
                var playlist = search.toSmartPlaylist(name: "Saved")
                playlist.excludeOffline = false
                let expected = Set(tracks.filter { search.matches(track: $0, virtualTags: labels[$0.id] ?? [:], sourceName: $0.sourceID.flatMap { Self.names[$0] }) }.map(\.id))
                let listed = Set(SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks, virtualTagDefinitions: tags, sourceNames: Self.names).map(\.id))
                let kind = isSingle ? String(text.prefix { $0 != ":" && $0 != "\"" }) + (text.contains("/") ? " regex" : "") : "several"
                if listed != expected, problems[kind] == nil {
                    let example = tracks.first { listed.symmetricDifference(expected).contains($0.id) }
                    problems[kind] = "round \(round) “\(text)”: \(listed.subtracting(expected).count) too many, \(expected.subtracting(listed).count) missing, such as "
                        + "“\(example?.title ?? "")” \(example?.format.rawValue ?? "") \(example?.customFields ?? [:]) \(example.flatMap { labels[$0.id]?["mine"] } ?? "")"
                }
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.sorted { $0.key < $1.key }.map { "[\($0.key)] \($0.value)" }.joined(separator: " ¦ "))
    }

    private func found(_ text: String, in track: Track, sourceName: String? = nil) -> [Bool] {
        let search = SearchQueryParser.parse(text)
        let names = track.sourceID.flatMap { id in sourceName.map { [id: $0] } } ?? [:]
        let playlist = search.toSmartPlaylist(name: "Saved")
        return [search.matches(track: track, sourceName: sourceName), !SmartPlaylistEvaluator().evaluate(playlist, tracks: [track], sourceNames: names).isEmpty]
    }

    func testASongWithoutATitleIsFoundByItsFileName() {
        let track = Track(filePath: "/disk/Rock/Night train.flac", title: "")
        XCTAssertEqual(found("title:night", in: track), [true, true])
        XCTAssertEqual(found("-title:night", in: track), [false, false])
        let untitled = SmartRulePredicate(field: .title, op: .isEmpty)
        XCTAssertTrue(SmartPlaylistEvaluator().matches(predicate: untitled, track: track), "It still has no title")
    }

    func testAPatternLooksAtOneFieldAtATime() {
        let track = Track(filePath: "/disk/1.flac", title: "Blue", artists: ["Anna", "Night Choir"], album: "Night")
        XCTAssertEqual(found("/blue.*night/", in: track), [false, false])
        XCTAssertEqual(found("-/blue.*night/", in: track), [true, true])
        XCTAssertEqual(found("/anna.*night/", in: track), [true, true], "The artists are shown together")
    }

    func testNumbersInCustomFieldsMeanTheSameInASavedSearch() {
        var track = Track(filePath: "/disk/1.flac", title: "Blue")
        for (text, isFound) in [("custom:mix:>7", false), ("-custom:mix:>7", true), ("custom:mix:!=7", false), ("-custom:mix:!=7", true), ("-custom:mix:5-9", true)] {
            XCTAssertEqual(found(text, in: track), [isFound, isFound], "\(text) without the field")
        }
        track.customFields = ["Mix": ["17"]]
        for (text, isFound) in [("custom:mix:>7", true), ("-custom:mix:>7", false), ("custom:mix:!=7", true), ("-custom:mix:!=17", true), ("custom:mix:7", true)] {
            XCTAssertEqual(found(text, in: track), [isFound, isFound], "\(text) with 17")
        }
    }

    func testASearchForAFolderLooksAtItsNameOnly() {
        var track = Track(filePath: "/disk/1.flac", title: "Blue")
        track.sourceID = UUID(uuidString: "0CAFE000-0000-4000-8000-000000000000")
        XCTAssertEqual(found("source:cafe", in: track, sourceName: "Main NAS"), [false, false])
        XCTAssertEqual(found("source:main", in: track, sourceName: "Main NAS"), [true, true])
        XCTAssertTrue(SearchQueryParser.parse("source:0cafe000-0000-4000-8000-000000000000").matches(track: track, sourceName: "Main NAS"))
    }

    func testALimitCutsTheListWhereAPlainCountDoes() {
        for round in rounds(60) {
            var random = Random(round &+ 9_000)
            let tracks = (0..<(1 + random.below(50))).map { song($0, &random) }
            var playlist = SmartPlaylist(name: "Limited", rootGroup: SmartRuleGroup(matchMode: random.pick(RuleMatchMode.allCases), children: (0..<random.below(3)).map { _ in
                .predicate(SmartRulePredicate(field: .rating, op: random.pick([.greaterThan, .lessThan, .equals]), value: "\(random.below(6) * 20)"))
            }), sortBy: random.pick(SmartSortField.allCases.filter { $0 != .random }), sortAscending: random.chance(50))
            playlist.wholeAlbumsMode = random.chance(50)
            playlist.excludeOffline = random.chance(50)
            let all = SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks.shuffled(using: &random))
            let limit = SmartPlaylistLimit(amount: random.below(25), unit: random.pick([.tracks, .albums, .minutes, .megabytes]))
            playlist.limit = limit
            let cut = SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks.shuffled(using: &random))
            let label = "round \(round) \(limit.amount) \(limit.unit) by \(playlist.sortBy) whole albums \(playlist.wholeAlbumsMode)"

            func album(_ track: Track) -> String { track.album.isEmpty ? track.id.uuidString : track.albumArtistDisplay.lowercased() + "|" + track.album.lowercased() }
            func fits(_ songs: [Track]) -> Bool {
                switch limit.unit {
                case .tracks: songs.count <= limit.amount
                case .albums: Set(songs.map(album)).count <= limit.amount
                case .minutes: songs.reduce(0) { $0 + $1.effectiveDurationSeconds } <= Double(limit.amount) * 60
                default: songs.reduce(0) { $0 + $1.fileSize } <= Int64(limit.amount) * 1_048_576
                }
            }
            // Songs or whole albums, one after another, until the next one does not fit.
            var parts: [[Track]] = []
            for track in all {
                if playlist.wholeAlbumsMode, let last = parts.last?.last, album(last) == album(track) { parts[parts.count - 1].append(track) } else { parts.append([track]) }
            }
            // An album that is too long on its own does not keep the others out.
            if playlist.wholeAlbumsMode { parts = Array(parts.drop { !fits($0) }) }
            var expected: [Track] = []
            // A limit of 0 lists nothing, not even a song without a length.
            for part in parts where limit.amount > 0 || playlist.wholeAlbumsMode {
                guard fits(expected + part) else { break }
                expected += part
            }
            XCTAssertEqual(cut.map(\.id), expected.map(\.id), label)
            XCTAssertEqual(Set(all.map(\.id)).count, all.count, label)
        }
    }
}
