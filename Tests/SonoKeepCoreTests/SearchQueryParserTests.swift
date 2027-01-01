import XCTest
@testable import SonoKeepCore

final class SearchQueryParserTests: XCTestCase {
    private let sourceID = UUID()

    private func makeFixtures() -> (miles: Track, beethoven: Track, bjork: Track, offlineMP3: Track) {
        let miles = Track(
            sourceID: sourceID,
            filePath: "/Volumes/HiRes/Jazz/Miles Davis/Kind of Blue/01 So What.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96000,
            bitDepth: 24,
            bitrateKbps: 2800,
            durationSeconds: 562,
            isLossless: true,
            isHiRes: true,
            replayGainTrackDb: -5.2,
            hasFrontCover: true,
            lyricsPlain: "Instrumental jazz masterpiece",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz", "Modal Jazz"],
            year: 1959,
            comment: "Recorded at 30th Street Studio",
            recordLabel: "Columbia",
            bpm: 136,
            composers: ["Miles Davis"],
            performers: ["John Coltrane", "Bill Evans"],
            moods: ["Cool", "Late Night"],
            styles: ["Hard Bop", "Modal"],
            customFields: ["edition": ["2013 HDtracks Remaster"]],
            rating: 100,
            playCount: 42,
            skipCount: 0
        )

        let beethoven = Track(
            sourceID: sourceID,
            filePath: "/Volumes/HiRes/Classical/Beethoven/Symphony No. 9 - I.dsf",
            format: .dsf,
            codecName: "DSD64",
            sampleRate: 2822400,
            bitDepth: 1,
            bitrateKbps: 5644,
            durationSeconds: 920,
            isLossless: true,
            isHiRes: true,
            title: "Symphony No. 9 in D minor: I. Allegro ma non troppo",
            artists: ["Berliner Philharmoniker", "Herbert von Karajan"],
            album: "Beethoven: 9 Symphonien",
            albumArtists: ["Herbert von Karajan"],
            genres: ["Classical"],
            year: 1963,
            recordLabel: "Deutsche Grammophon",
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            movement: "I. Allegro ma non troppo",
            conductors: ["Herbert von Karajan"],
            performers: ["Berliner Philharmoniker"],
            rating: 80,
            playCount: 8,
            skipCount: 1
        )

        let bjork = Track(
            sourceID: sourceID,
            filePath: "/Users/me/Music/Björk/Homogenic/01 Hunter.flac",
            format: .flac,
            sampleRate: 44100,
            bitDepth: 16,
            bitrateKbps: 920,
            durationSeconds: 255,
            isLossless: true,
            title: "Hunter (Café Session)",
            artists: ["Björk"],
            album: "Homogenic",
            albumArtists: ["Björk"],
            genres: ["Electronic", "Art Pop"],
            year: 1997,
            recordLabel: "One Little Indian",
            moods: ["Atmospheric"],
            rating: 60,
            playCount: 0,
            skipCount: 0
        )

        let offlineMP3 = Track(
            sourceID: sourceID,
            filePath: "/Volumes/USB/Pop/Live Bootleg.mp3",
            isOffline: true,
            isCorrupt: true,
            format: .mp3,
            sampleRate: 44100,
            bitDepth: 16,
            bitrateKbps: 192,
            durationSeconds: 210,
            isLossless: false,
            title: "Live Bootleg",
            artists: ["Unknown Band"],
            album: "Bootlegs",
            genres: ["Pop"],
            year: 2005,
            rating: 20,
            playCount: 1,
            skipCount: 5
        )

        return (miles, beethoven, bjork, offlineMP3)
    }

    func testFreeTextDiacriticsAndQuotedPhrases() {
        let f = makeFixtures()

        // Unicode diacritic & case insensitive matching
        let bjorkQuery = SearchQueryParser.parse("bjork cafe")
        XCTAssertTrue(bjorkQuery.matches(track: f.bjork))
        XCTAssertFalse(bjorkQuery.matches(track: f.miles))

        // Quoted phrase
        let phraseQuery = SearchQueryParser.parse("\"kind of blue\"")
        XCTAssertTrue(phraseQuery.matches(track: f.miles))
        XCTAssertFalse(phraseQuery.matches(track: f.beethoven))

        // Phrase mismatch when words are separated
        let badPhrase = SearchQueryParser.parse("\"kind blue\"")
        XCTAssertFalse(badPhrase.matches(track: f.miles))
    }

    func testApostrophesAndACopiedDashFindTheSong() async throws {
        let db = try LibraryDatabase.inMemory()
        var curly = Track(filePath: "/music/1.flac", title: "Don\u{2019}t Stop")
        curly.artists = ["Some Band"]
        var straight = Track(filePath: "/music/2.flac", title: "Can't Wait")
        straight.artists = ["Some Band"]
        try await db.upsertTracks([curly, straight])

        let expected: [(query: String, song: UUID)] = [
            ("don't stop", curly.id), ("title:\"don't stop\"", curly.id), ("don\u{2019}t", curly.id),
            ("can\u{2019}t", straight.id), ("can't", straight.id),
            ("Some Band - Can't Wait", straight.id), ("Some Band \u{2013} Don\u{2019}t Stop", curly.id)
        ]
        for (text, song) in expected {
            let query = SearchQueryParser.parse(text)
            let found = try await db.searchTrackIDs(query: query)
            XCTAssertEqual(found, [song], text)
            let playlist = query.toSmartPlaylist(name: "Found")
            let listed = SmartPlaylistEvaluator().evaluate(playlist, tracks: [curly, straight]).map(\.id)
            XCTAssertEqual(listed, [song], text)
        }
        XCTAssertTrue(SearchQueryParser.parse("band -stop").matches(track: straight))
        XCTAssertFalse(SearchQueryParser.parse("band -stop").matches(track: curly))
        XCTAssertTrue(SearchQueryParser.parse("\" - \"").matches(track: Track(filePath: "/music/a - b.flac")))
    }

    func testCurlyQuotationMarksKeepWordsTogether() {
        var track = Track(filePath: "/music/1.flac", title: "7\u{201D} Version", album: "Kind of Blue")
        track.artists = ["Some Band"]
        for query in ["album:\u{201C}Kind of Blue\u{201D}", "album:\u{201D}Kind of Blue\u{201D}", "\u{201C}Kind of Blue\u{201D} band",
                      "\u{201E}Kind of Blue\u{201C}", "album:\u{201C}Kind of", "7\u{201D} Version", "\"7\u{201D} Version\"", "/7\u{201D}/",
                      "-album:\u{201C}Blue of Kind\u{201D}"] {
            XCTAssertTrue(SearchQueryParser.parse(query).matches(track: track), query)
        }
        XCTAssertFalse(SearchQueryParser.parse("album:\u{201C}Blue of Kind\u{201D}").matches(track: track))
        XCTAssertFalse(SearchQueryParser.parse("\u{201C}Blue of Kind\u{201D}").matches(track: track))
    }

    func testAllFieldScopesNumericRangesAndStarRatingShorthand() {
        let f = makeFixtures()
        let vEngine = VirtualTagEngine.shared
        let milesVTags = vEngine.evaluateAll(definitions: VirtualTagDefinition.builtIns, for: f.miles)
        let bjorkVTags = vEngine.evaluateAll(definitions: VirtualTagDefinition.builtIns, for: f.bjork)

        XCTAssertTrue(SearchQueryParser.parse("title:\"So What\"").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("artist:miles").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("album:\"Kind of Blue\"").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("albumartist:karajan").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("genre:modal").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("composer:beethoven").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("work:\"Op. 125\"").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("movement:allegro").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("conductor:karajan").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("performer:coltrane").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("label:columbia").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("comment:studio").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("mood:cool").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("style:bop").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("path:/Volumes/HiRes/Jazz").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("source:\"Main NAS\"").matches(track: f.miles, sourceName: "Main NAS"))

        // Ranges & comparisons
        XCTAssertTrue(SearchQueryParser.parse("year:1959..1969").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("year:1959..1969").matches(track: f.beethoven))
        XCTAssertFalse(SearchQueryParser.parse("year:1959..1969").matches(track: f.bjork))
        XCTAssertTrue(SearchQueryParser.parse("year:>=1990").matches(track: f.bjork))
        XCTAssertTrue(SearchQueryParser.parse("decade:1950s").matches(track: f.miles))
        XCTAssertFalse(SearchQueryParser.parse("decade:1960s").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("format:dsd").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("bitrate:>320").matches(track: f.miles))
        XCTAssertFalse(SearchQueryParser.parse("bitrate:>320").matches(track: f.offlineMP3))
        XCTAssertTrue(SearchQueryParser.parse("samplerate:>=96k").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("bitdepth:24").matches(track: f.miles))

        // Rating: both 0..5 star shorthand AND 0..100 raw scale
        XCTAssertTrue(SearchQueryParser.parse("rating:>=4").matches(track: f.beethoven)) // 4*20 = 80
        XCTAssertTrue(SearchQueryParser.parse("rating:>=4").matches(track: f.miles))     // 100 >= 80
        XCTAssertFalse(SearchQueryParser.parse("rating:>=4").matches(track: f.bjork))    // 60 < 80
        XCTAssertTrue(SearchQueryParser.parse("rating:>=80").matches(track: f.beethoven))
        XCTAssertTrue(SearchQueryParser.parse("plays:0").matches(track: f.bjork))
        XCTAssertTrue(SearchQueryParser.parse("skips:>=5").matches(track: f.offlineMP3))

        // Boolean & has: attributes
        XCTAssertTrue(SearchQueryParser.parse("hires:true lossless:true").matches(track: f.miles))
        XCTAssertTrue(SearchQueryParser.parse("hires:false lossless:true").matches(track: f.bjork))
        XCTAssertTrue(SearchQueryParser.parse("offline:true corrupt:true").matches(track: f.offlineMP3))
        XCTAssertTrue(SearchQueryParser.parse("has:artwork has:lyrics has:replaygain").matches(track: f.miles))
        XCTAssertFalse(SearchQueryParser.parse("has:artwork").matches(track: f.offlineMP3))

        // Virtual tags & custom fields
        XCTAssertTrue(SearchQueryParser.parse("virtual:decade:1950s").matches(track: f.miles, virtualTags: milesVTags))
        XCTAssertTrue(SearchQueryParser.parse("virtual:hi_res:\"CD Lossless\"").matches(track: f.bjork, virtualTags: bjorkVTags))
        XCTAssertEqual(SearchQueryParser.parse("jazz -virtual:Decade:1950s (virtual:hi_res:Lossy OR year:1959)").virtualTagKeys, ["decade", "hi_res"])
        XCTAssertEqual(SearchQueryParser.parse("jazz year:1959").virtualTagKeys, [])
        XCTAssertTrue(SearchQueryParser.parse("custom:edition:HDtracks").matches(track: f.miles))
    }

    func testRegexLiteralsAndBooleanLogic() {
        let f = makeFixtures()

        let regexTitle = SearchQueryParser.parse(#"title:/^symphony\s+no/i"#)
        XCTAssertTrue(regexTitle.matches(track: f.beethoven))
        XCTAssertFalse(regexTitle.matches(track: f.miles))

        let freeRegex = SearchQueryParser.parse(#"/coltrane|karajan/i"#)
        XCTAssertTrue(freeRegex.matches(track: f.miles))
        XCTAssertTrue(freeRegex.matches(track: f.beethoven))
        XCTAssertFalse(freeRegex.matches(track: f.bjork))

        // Boolean precedence & grouping: (genre:jazz OR genre:classical) AND NOT offline:true
        let boolQuery = SearchQueryParser.parse("(genre:jazz OR genre:classical) -offline:true hires:true")
        XCTAssertTrue(boolQuery.matches(track: f.miles))
        XCTAssertTrue(boolQuery.matches(track: f.beethoven))
        XCTAssertFalse(boolQuery.matches(track: f.bjork))
        XCTAssertFalse(boolQuery.matches(track: f.offlineMP3))

        let notQuery = SearchQueryParser.parse("NOT genre:pop AND NOT genre:electronic")
        XCTAssertTrue(notQuery.matches(track: f.miles))
        XCTAssertTrue(notQuery.matches(track: f.beethoven))
        XCTAssertFalse(notQuery.matches(track: f.bjork))
        XCTAssertFalse(notQuery.matches(track: f.offlineMP3))
    }

    func testFTSExtractionAndToSmartPlaylistEquivalence() {
        let f = makeFixtures()
        let all = [f.miles, f.beethoven, f.bjork, f.offlineMP3]
        let evaluator = SmartPlaylistEvaluator()

        // FTS extraction checks
        XCTAssertEqual(SearchQueryParser.parse("miles davis").ftsMatchQuery(), "(\"miles\"* AND \"davis\"*)")
        XCTAssertEqual(SearchQueryParser.parse("\"kind of blue\"").ftsMatchQuery(), "\"kind of blue\"")
        XCTAssertEqual(SearchQueryParser.parse("miles OR beethoven").ftsMatchQuery(), "(\"miles\"* OR \"beethoven\"*)")
        XCTAssertNil(SearchQueryParser.parse("miles OR year:1959").ftsMatchQuery())
        XCTAssertNil(SearchQueryParser.parse("NOT pop").ftsMatchQuery())

        // Convert complex boolean search (with NOT + OR + range + rating) to SmartPlaylist and verify identical matches!
        let complexQueries = [
            "(genre:jazz OR genre:classical) year:1959..1969 rating:>=4",
            "NOT (genre:pop OR genre:electronic) hires:true",
            "artist:miles -year:1970..1999",
            "virtual:decade:1950s custom:edition:HDtracks",
            #"title:/^symphony\s+no/i"#
        ]

        for raw in complexQueries {
            let parsed = SearchQueryParser.parse(raw)
            let smart = parsed.toSmartPlaylist(name: "Converted")
            let fromSearch = Set(all.filter { parsed.matches(track: $0) }.map(\.id))
            let fromSmart = Set(evaluator.evaluate(smart, tracks: all).map(\.id))
            XCTAssertEqual(fromSearch, fromSmart, "Mismatch between SearchQuery and converted SmartPlaylist for: \(raw)")
        }

        // Strict parse throws on invalid regex or unclosed paren
        XCTAssertThrowsError(try SearchQueryParser.parseStrict("(genre:jazz"))
        XCTAssertThrowsError(try SearchQueryParser.parseStrict("title:/[bad/i"))
        // Non-strict instant parse never crashes while user is typing
        XCTAssertNotNil(SearchQueryParser.parse("(genre:jazz").root)
    }

    func testDynamicRangeHasReplayGainAndNegatedRegexSmartPlaylistRoundTrip() {
        let audiophile = Track(
            filePath: "/m/1.flac",
            format: .flac,
            replayGainTrackDb: -5.4,
            dynamicRangeDR: 14,
            peakToLoudnessRatio: 15.8,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            genres: ["Jazz"]
        )
        let albumRGOnly = Track(
            filePath: "/m/2.flac",
            format: .flac,
            replayGainAlbumDb: -6.2,
            dynamicRangeDR: 10,
            peakToLoudnessRatio: 11.1,
            title: "Live at Village Vanguard",
            artists: ["Bill Evans"],
            album: "Sunday at the Village Vanguard",
            genres: ["Jazz"]
        )
        let compressedDemo = Track(
            filePath: "/m/3.mp3",
            format: .mp3,
            dynamicRangeDR: 6,
            peakToLoudnessRatio: 7.0,
            title: "Studio Demo Mix",
            artists: ["Loud Band"],
            album: "Brickwall",
            genres: ["Rock"]
        )
        let unmeasured = Track(
            filePath: "/m/4.mp3",
            format: .mp3,
            dynamicRangeDR: nil,
            title: "Acoustic Sketch",
            artists: ["Soloist"],
            album: "Sketches",
            genres: ["Folk"]
        )

        let all = [audiophile, albumRGOnly, compressedDemo, unmeasured]
        let evaluator = SmartPlaylistEvaluator()

        // 1. dr: numeric / range / prefix filters
        let drGe10 = SearchQueryParser.parse("dr:>=10")
        XCTAssertEqual(Set(all.filter { drGe10.matches(track: $0) }.map(\.id)), Set([audiophile.id, albumRGOnly.id]))

        let drRange = SearchQueryParser.parse("dr:8..14")
        XCTAssertEqual(Set(all.filter { drRange.matches(track: $0) }.map(\.id)), Set([audiophile.id, albumRGOnly.id]))

        let drLt7 = SearchQueryParser.parse("dr:<7")
        XCTAssertEqual(all.filter { drLt7.matches(track: $0) }.map(\.id), [compressedDemo.id])

        let drExactPrefix = SearchQueryParser.parse("dr:DR14")
        XCTAssertEqual(all.filter { drExactPrefix.matches(track: $0) }.map(\.id), [audiophile.id])

        // 2. has:replaygain matches track-level OR album-level ReplayGain AND converts to SmartRuleField.hasReplayGain
        let hasRG = SearchQueryParser.parse("has:replaygain")
        XCTAssertEqual(Set(all.filter { hasRG.matches(track: $0) }.map(\.id)), Set([audiophile.id, albumRGOnly.id]))

        let hasRGSmart = hasRG.toSmartPlaylist(name: "Has RG")
        if case .predicate(let pred) = hasRGSmart.rootGroup.children.first {
            XCTAssertEqual(pred.field, .hasReplayGain)
            XCTAssertEqual(pred.op, .isTrue)
        } else {
            XCTFail("Expected SmartRulePredicate for has:replaygain")
        }

        let noRG = SearchQueryParser.parse("-has:replaygain")
        let noRGSmart = noRG.toSmartPlaylist(name: "No RG")
        if case .predicate(let pred) = noRGSmart.rootGroup.children.first {
            XCTAssertEqual(pred.field, .hasReplayGain)
            XCTAssertEqual(pred.op, .isFalse)
        } else {
            XCTFail("Expected SmartRulePredicate for -has:replaygain")
        }

        // 3. Negated regex converts to SmartRuleOperator.regexNotMatches instead of silently dropping negation!
        let negFieldRegex = SearchQueryParser.parse("-title:/live/i")
        let negFieldSmart = negFieldRegex.toSmartPlaylist(name: "No Live")
        if case .predicate(let pred) = negFieldSmart.rootGroup.children.first {
            XCTAssertEqual(pred.field, .title)
            XCTAssertEqual(pred.op, .regexNotMatches)
            XCTAssertEqual(pred.value, "(?i)live")
        } else {
            XCTFail("Expected SmartRulePredicate(.title, .regexNotMatches) for -title:/live/i")
        }

        let negFreeRegex = SearchQueryParser.parse("-/demo/i")
        let negFreeSmart = negFreeRegex.toSmartPlaylist(name: "No Demo")
        if case .predicate(let pred) = negFreeSmart.rootGroup.children.first {
            XCTAssertEqual(pred.field, .anyText)
            XCTAssertEqual(pred.op, .regexNotMatches)
            XCTAssertEqual(pred.value, "(?i)demo")
        } else {
            XCTFail("Expected SmartRulePredicate(.anyText, .regexNotMatches) for -/demo/i")
        }

        // 4. Full SearchQuery <-> SmartPlaylist evaluation equivalence across all new syntax
        let roundTripQueries = [
            "dr:>=10",
            "dr:8..14",
            "dr:<7",
            "dr:!=10",
            "-dr:!=10",
            "-originalyear:!=1986",
            "has:replaygain",
            "-has:replaygain",
            "-title:/live/i",
            "-/demo/i",
            "NOT title:/live/i AND NOT /demo/i",
            "NOT (title:/live/i OR title:/demo/i) has:replaygain dr:>=10"
        ]

        for raw in roundTripQueries {
            let parsed = SearchQueryParser.parse(raw)
            let smart = parsed.toSmartPlaylist(name: "RoundTrip")
            let fromSearch = Set(all.filter { parsed.matches(track: $0) }.map(\.id))
            let fromSmart = Set(evaluator.evaluate(smart, tracks: all).map(\.id))
            XCTAssertEqual(fromSearch, fromSmart, "Roundtrip mismatch for query: \(raw)")
        }
    }

    func testCaseInsensitiveRegexByDefaultAndReDoSGuards() throws {
        let lowerJazz = Track(filePath: "/m/1.flac", title: "late night jazz", genres: ["jazz"])
        let titleJazz = Track(filePath: "/m/2.flac", title: "Modal Jazz", genres: ["Jazz"])
        let upperJazz = Track(filePath: "/m/3.flac", title: "BLUE NOTE JAZZ", genres: ["JAZZ"])
        let rockTrack = Track(filePath: "/m/4.flac", title: "Electric Guitar", genres: ["Rock"])
        let all = [lowerJazz, titleJazz, upperJazz, rockTrack]

        // Free-form /jazz/ WITHOUT /i flag MUST match "jazz", "Jazz", and "JAZZ"
        let bareRegex = SearchQueryParser.parse("/jazz/")
        XCTAssertTrue(bareRegex.matches(track: lowerJazz))
        XCTAssertTrue(bareRegex.matches(track: titleJazz))
        XCTAssertTrue(bareRegex.matches(track: upperJazz))
        XCTAssertFalse(bareRegex.matches(track: rockTrack))

        // Field-scoped regex without /i flag MUST also be case-insensitive by default
        let fieldRegex = SearchQueryParser.parse("genre:/^jazz$/")
        XCTAssertTrue(fieldRegex.matches(track: lowerJazz))
        XCTAssertTrue(fieldRegex.matches(track: titleJazz))
        XCTAssertTrue(fieldRegex.matches(track: upperJazz))
        XCTAssertFalse(fieldRegex.matches(track: rockTrack))

        // Explicit /i flag continues working identically
        let explicitFlagRegex = SearchQueryParser.parse("/jazz/i")
        XCTAssertEqual(
            Set(all.filter { explicitFlagRegex.matches(track: $0) }.map(\.id)),
            Set([lowerJazz.id, titleJazz.id, upperJazz.id])
        )

        // SmartPlaylist conversion preserves case-insensitive behavior for /jazz/
        let smart = bareRegex.toSmartPlaylist(name: "Jazz Regex")
        let evaluator = SmartPlaylistEvaluator()
        XCTAssertEqual(
            Set(evaluator.evaluate(smart, tracks: all).map(\.id)),
            Set([lowerJazz.id, titleJazz.id, upperJazz.id])
        )

        // ReDoS safety guards must remain strictly intact
        XCTAssertFalse(SearchRegex.isSafePattern("(a+)+"))
        XCTAssertFalse(SearchRegex.isSafePattern("([a-zA-Z]+)*"))
        XCTAssertFalse(SearchRegex.isSafePattern("(a|aa)+"))
        XCTAssertFalse(SearchRegex.isSafePattern(#"(jazz)\1"#))
        XCTAssertThrowsError(try SearchQueryParser.parseStrict("/(a+)+/"))
        XCTAssertFalse(SearchQueryParser.parse("/(a+)+/").matches(track: titleJazz))
    }
}
