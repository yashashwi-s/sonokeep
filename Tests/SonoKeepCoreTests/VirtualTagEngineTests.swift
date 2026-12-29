import XCTest
@testable import SonoKeepCore

final class VirtualTagEngineTests: XCTestCase {
    private let engine = VirtualTagEngine()

    func testBuiltInDecade() {
        let def = VirtualTagDefinition.builtIns.first { $0.key == "decade" }!
        let track1975 = Track(filePath: "/music/a.flac", year: 1975)
        let track1959 = Track(filePath: "/music/b.flac", year: 1959)
        let trackNoYear = Track(filePath: "/music/c.flac", year: nil)

        XCTAssertEqual(engine.evaluate(definition: def, for: track1975), "1970s")
        XCTAssertEqual(engine.evaluate(definition: def, for: track1959), "1950s")
        XCTAssertEqual(engine.evaluate(definition: def, for: trackNoYear), "Unknown")
    }

    func testBuiltInHiResAndQualityTier() {
        let hiResDef = VirtualTagDefinition.builtIns.first { $0.key == "hi_res" }!
        let tierDef = VirtualTagDefinition.builtIns.first { $0.key == "quality_tier" }!

        let dsd = Track(filePath: "/m/dsd.dsf", format: .dsf, sampleRate: 2822400, bitDepth: 1, isLossless: true, isHiRes: true)
        let ultra = Track(filePath: "/m/192.flac", format: .flac, sampleRate: 192000, bitDepth: 24, isLossless: true, isHiRes: true)
        let hiResPCM = Track(filePath: "/m/96.flac", format: .flac, sampleRate: 96000, bitDepth: 24, isLossless: true)
        let cdLossless = Track(filePath: "/m/44.flac", format: .flac, sampleRate: 44100, bitDepth: 16, isLossless: true)
        let highLossy = Track(filePath: "/m/320.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, bitrateKbps: 320, isLossless: false)
        let stdLossy = Track(filePath: "/m/128.mp3", format: .mp3, sampleRate: 44100, bitDepth: 16, bitrateKbps: 128, isLossless: false)

        XCTAssertEqual(engine.evaluate(definition: hiResDef, for: dsd), "Hi-Res")
        XCTAssertEqual(engine.evaluate(definition: hiResDef, for: ultra), "Hi-Res")
        XCTAssertEqual(engine.evaluate(definition: hiResDef, for: hiResPCM), "Hi-Res")
        XCTAssertEqual(engine.evaluate(definition: hiResDef, for: cdLossless), "CD Lossless")
        XCTAssertEqual(engine.evaluate(definition: hiResDef, for: highLossy), "Lossy")

        XCTAssertEqual(engine.evaluate(definition: tierDef, for: dsd), "DSD")
        XCTAssertEqual(engine.evaluate(definition: tierDef, for: ultra), "Ultra Hi-Res (176kHz+)")
        XCTAssertEqual(engine.evaluate(definition: tierDef, for: hiResPCM), "Hi-Res PCM")
        XCTAssertEqual(engine.evaluate(definition: tierDef, for: cdLossless), "Lossless")
        XCTAssertEqual(engine.evaluate(definition: tierDef, for: highLossy), "High Bitrate Lossy")
        XCTAssertEqual(engine.evaluate(definition: tierDef, for: stdLossy), "Standard Lossy")
    }

    func testBuiltInDisplayArtistClassicalAndPlayStatus() {
        let displayArtistDef = VirtualTagDefinition.builtIns.first { $0.key == "display_artist" }!
        let classicalDef = VirtualTagDefinition.builtIns.first { $0.key == "classical_work_key" }!
        let playStatusDef = VirtualTagDefinition.builtIns.first { $0.key == "play_status" }!

        let classical = Track(
            filePath: "/m/sym9.flac",
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            rating: 100,
            playCount: 12
        )
        let pop = Track(
            filePath: "/m/pop.mp3",
            artists: ["Miles Davis"],
            albumArtists: ["Miles Davis Quintet"],
            rating: 40,
            playCount: 3
        )
        let blank = Track(filePath: "/m/blank.mp3", rating: 0, playCount: 0)

        XCTAssertEqual(engine.evaluate(definition: displayArtistDef, for: pop), "Miles Davis Quintet")
        XCTAssertEqual(engine.evaluate(definition: displayArtistDef, for: classical), "Ludwig van Beethoven")
        XCTAssertEqual(engine.evaluate(definition: displayArtistDef, for: blank), "Unknown Artist")

        XCTAssertEqual(
            engine.evaluate(definition: classicalDef, for: classical),
            "Ludwig van Beethoven · Symphony No. 9 in D minor, Op. 125"
        )
        XCTAssertEqual(engine.evaluate(definition: classicalDef, for: pop), "")

        XCTAssertEqual(engine.evaluate(definition: playStatusDef, for: blank), "Never Played")
        XCTAssertEqual(engine.evaluate(definition: playStatusDef, for: classical), "Favorite")
        XCTAssertEqual(engine.evaluate(definition: playStatusDef, for: pop), "Played")
    }

    func testEvaluateAllAndAllFunctionsAndOperators() throws {
        let track = Track(
            filePath: "/Volumes/Audio/Jazz/Blue Note/01 - So What.flac",
            isOffline: false,
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            channels: 2,
            bitrateKbps: 2800,
            durationSeconds: 562.4,
            isLossless: true,
            hasFrontCover: true,
            lyricsPlain: "Instrumental",
            title: "  So What (Remaster 2013)  ",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz", "Modal Jazz"],
            trackNumber: 1,
            discNumber: 1,
            year: 1959,
            originalYear: 1959,
            comment: "Classic Columbia LP",
            grouping: "Modal",
            recordLabel: "Columbia",
            bpm: 136,
            isCompilation: false,
            composers: ["Miles Davis"],
            work: "Modal Suite",
            movement: "I. So What",
            conductors: ["Gil Evans"],
            performers: ["John Coltrane", "Bill Evans"],
            customFields: ["CATALOG": ["CL 1355"], "EDITION": ["Mono Remaster"]],
            rating: 100,
            playCount: 15,
            skipCount: 1
        )

        let allBuiltIns = engine.evaluateAll(definitions: VirtualTagDefinition.builtIns, for: track)
        XCTAssertEqual(allBuiltIns["decade"], "1950s")
        XCTAssertEqual(allBuiltIns["hi_res"], "Hi-Res")
        XCTAssertEqual(allBuiltIns["quality_tier"], "Hi-Res PCM")
        XCTAssertEqual(allBuiltIns["display_artist"], "Miles Davis")
        XCTAssertEqual(allBuiltIns["play_status"], "Favorite")

        // String, math, custom, regex, boolean, arithmetic functions
        XCTAssertEqual(try engine.evaluate(expression: #"trim(title)"#, for: track), "So What (Remaster 2013)")
        XCTAssertEqual(try engine.evaluate(expression: #"lower(album)"#, for: track), "kind of blue")
        XCTAssertEqual(try engine.evaluate(expression: #"upper(record_label)"#, for: track), "COLUMBIA")
        XCTAssertEqual(try engine.evaluate(expression: #"contains(genre, "Modal")"#, for: track), "true")
        XCTAssertEqual(try engine.evaluate(expression: #"startswith(album, "Kind")"#, for: track), "true")
        XCTAssertEqual(try engine.evaluate(expression: #"endswith(file_path, ".flac")"#, for: track), "true")
        XCTAssertEqual(try engine.evaluate(expression: #"regex(title, "Remaster\\s+\\d{4}")"#, for: track), "true")
        XCTAssertEqual(try engine.evaluate(expression: #"regex(title, "Remaster\\s+(\\d{4})", 1)"#, for: track), "2013")
        XCTAssertEqual(try engine.evaluate(expression: #"replace(album, "Blue", "Gold")"#, for: track), "Kind of Gold")
        XCTAssertEqual(try engine.evaluate(expression: #"split(file_path, "/", -2)"#, for: track), "Blue Note")
        XCTAssertEqual(try engine.evaluate(expression: #"len(album)"#, for: track), "12")
        XCTAssertEqual(try engine.evaluate(expression: #"custom("catalog")"#, for: track), "CL 1355")
        XCTAssertEqual(try engine.evaluate(expression: #"ceil(duration / 60)"#, for: track), "10")
        XCTAssertEqual(try engine.evaluate(expression: #"round(duration / 60)"#, for: track), "9")
        XCTAssertEqual(try engine.evaluate(expression: #"bpm % 10"#, for: track), "6")
        XCTAssertEqual(try engine.evaluate(expression: #"if(has_artwork && has_lyrics && !is_offline && !is_compilation, "Ready", "No")"#, for: track), "Ready")
        XCTAssertEqual(try engine.evaluate(expression: #"if(channels == 2 && bit_depth >= 24 && track_number == 1 && disc_number == 1 && original_year == 1959 && skip_count < 5, "Match", "Miss")"#, for: track), "Match")
        XCTAssertEqual(try engine.evaluate(expression: #"concat(conductor, " / ", performer, " / ", movement, " / ", grouping, " / ", comment, " / ", format)"#, for: track), "Gil Evans / John Coltrane; Bill Evans / I. So What / Modal / Classic Columbia LP / FLAC")

        // Lazy `if` short-circuit prevents division by zero on untaken branch
        XCTAssertEqual(try engine.evaluate(expression: #"if(false, 1 / 0, "Safe")"#, for: track), "Safe")
    }

    func testValidationAndErrorHandling() {
        for builtIn in VirtualTagDefinition.builtIns {
            if case .failure(let err) = engine.validate(expression: builtIn.expression) {
                XCTFail("Built-in expression '\(builtIn.key)' failed validation: \(err)")
            }
        }

        let invalidExpressions = [
            "",
            "   ",
            "unknown_field == 1",
            "unknown_func(title)",
            "if(year > 0, \"A\")",
            "\"unterminated string",
            "(year > 1990",
            "year = 1990",
            "regex(title, \"[unclosed\")",
            "year > 1990 extra_token"
        ]

        for expr in invalidExpressions {
            if case .success = engine.validate(expression: expr) {
                XCTFail("Expected invalid expression to fail validation: \(expr)")
            }
        }

        let track = Track(filePath: "/m/a.flac", playCount: 10, skipCount: 0)
        XCTAssertThrowsError(try engine.evaluate(expression: "play_count / skip_count", for: track))
    }

    func testDynamicRangePLRAndHasReplayGainBindings() throws {
        let drExpr = #"if(dr >= 12, "Audiophile DR", if(dr >= 8, "Good DR", "Compressed"))"#
        if case .failure(let err) = engine.validate(expression: drExpr) {
            XCTFail("Expected DR expression to validate cleanly: \(err)")
        }

        let audiophile = Track(
            filePath: "/m/hi.flac",
            replayGainTrackDb: -4.2,
            dynamicRangeDR: 14,
            peakToLoudnessRatio: 15.5
        )
        let good = Track(
            filePath: "/m/mid.flac",
            replayGainAlbumDb: -6.1,
            dynamicRangeDR: 9,
            peakToLoudnessRatio: 10.25
        )
        let compressed = Track(
            filePath: "/m/low.mp3",
            dynamicRangeDR: 5,
            peakToLoudnessRatio: 6.0
        )
        let unmeasured = Track(
            filePath: "/m/nil.mp3",
            dynamicRangeDR: nil,
            peakToLoudnessRatio: nil
        )

        XCTAssertEqual(try engine.evaluate(expression: drExpr, for: audiophile), "Audiophile DR")
        XCTAssertEqual(try engine.evaluate(expression: drExpr, for: good), "Good DR")
        XCTAssertEqual(try engine.evaluate(expression: drExpr, for: compressed), "Compressed")
        XCTAssertEqual(try engine.evaluate(expression: drExpr, for: unmeasured), "Compressed")

        // Numeric & nil-default bindings for dr, plr, has_replaygain
        XCTAssertEqual(try engine.evaluate(expression: "dr", for: audiophile), "14")
        XCTAssertEqual(try engine.evaluate(expression: "dr", for: unmeasured), "0")
        XCTAssertEqual(try engine.evaluate(expression: "plr", for: audiophile), "15.5")
        XCTAssertEqual(try engine.evaluate(expression: "plr", for: unmeasured), "0")
        XCTAssertEqual(try engine.evaluate(expression: "has_replaygain", for: audiophile), "true")
        XCTAssertEqual(try engine.evaluate(expression: "has_replaygain", for: good), "true")
        XCTAssertEqual(try engine.evaluate(expression: "has_replaygain", for: compressed), "false")
        XCTAssertEqual(try engine.evaluate(expression: #"if(has_replaygain && plr >= 12, concat("DR", dr), "No RG")"#, for: audiophile), "DR14")
        XCTAssertEqual(try engine.evaluate(expression: #"if(has_replaygain && plr >= 12, concat("DR", dr), "No RG")"#, for: compressed), "No RG")
    }

    func testDeeplyNestedExpressionsRejectWithoutStackOverflow() {
        let track = Track(filePath: "/m/a.flac", title: "Alpha")
        let deepParens = String(repeating: "(", count: 5_000) + "title" + String(repeating: ")", count: 5_000)
        let deepUnary = String(repeating: "!", count: 5_000) + "true"
        let deepCalls = String(repeating: "upper(", count: 200) + "title" + String(repeating: ")", count: 200)

        for expr in [deepParens, deepUnary, deepCalls] {
            if case .success = engine.validate(expression: expr) {
                XCTFail("Expected deeply nested expression to be rejected")
            }
            XCTAssertThrowsError(try engine.evaluate(expression: expr, for: track))
        }
    }

    func testExtremeNumericArgumentsInStringFunctionsNeverCrash() throws {
        let track = Track(filePath: "/m/a.flac", title: "Hello World")
        XCTAssertEqual(try engine.evaluate(expression: #"substr(title, 999999999999999999999999999999)"#, for: track), "")
        XCTAssertEqual(try engine.evaluate(expression: #"substr(title, 1, 999999999999999999999999999999)"#, for: track), "ello World")
        XCTAssertEqual(try engine.evaluate(expression: #"split(title, " ", 999999999999999999999999999999)"#, for: track), "")
        XCTAssertEqual(try engine.evaluate(expression: #"split(title, " ", -999999999999999999999999999999)"#, for: track), "")
        XCTAssertEqual(try engine.evaluate(expression: #"regex(title, "(Hello)", 999999999999999999999999999999)"#, for: track), "")
    }

    func testDeepNestedLookupTableWorksOnCurrentAndDetachedTask() async {
        func makeLookupTag(levels: Int) -> VirtualTagDefinition {
            let expr = (1...levels).map { "if(genre == \"Genre \($0)\", \"Shelf \($0)\", " }.joined()
                + "\"Other\"" + String(repeating: ")", count: levels)
            return VirtualTagDefinition(key: "shelf_\(levels)", displayName: "Shelf", expression: expr)
        }

        for levels in [70, 128] {
            let tag = makeLookupTag(levels: levels)
            if case .failure(let error) = engine.validate(expression: tag.expression) {
                XCTFail("Expected \(levels)-level lookup formula to validate: \(error)")
            }
            let values = ["Genre 1", "Genre \(levels)", "Polka"].map {
                engine.evaluate(definition: tag, for: Track(filePath: "/Music/a.flac", title: "A", genres: [$0]))
            }
            XCTAssertEqual(values, ["Shelf 1", "Shelf \(levels)", "Other"])

            let detachedValues = await Task.detached {
                let bgEngine = VirtualTagEngine()
                return ["Genre 1", "Genre \(levels)", "Polka"].map {
                    bgEngine.evaluate(definition: tag, for: Track(filePath: "/Music/a.flac", title: "A", genres: [$0]))
                }
            }.value
            XCTAssertEqual(detachedValues, ["Shelf 1", "Shelf \(levels)", "Other"])
        }
    }

    /// The editor shows these sentences below the formula, in the language of the Mac.
    func testMistakesInAFormulaAreNamed() {
        func message(_ formula: String) -> String {
            guard case .failure(let error) = VirtualTagEngine.shared.validate(expression: formula) else { return "no mistake" }
            return error.localizedDescription
        }
        for (formula, words) in [
            ("if(rating > 3, \"a\")", "needs this number of values: 3. It has 2."), ("coalesce()", "at least 1"),
            ("nothing(1)", "Unknown function 'nothing'"), ("rating = 3", "did you mean '=='"), ("(1 + 2", "Missing ')'"),
            ("\"open", "position 0 has no closing quote"), ("", "cannot be empty"), ("1 2", "Unexpected text")
        ] { XCTAssertTrue(message(formula).contains(words), "\(formula): \(message(formula))") }
    }
}
