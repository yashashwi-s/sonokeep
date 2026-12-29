import XCTest
@testable import SonoKeepCore

final class CoreCrashSafetyTests: XCTestCase {
    private let virtualTagEngine = VirtualTagEngine()

    func testVirtualTagRegexOutOfRangeAndNonFiniteGroupIndex() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "-1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "nan")"#, for: track), "a")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", "-inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"regex("abc", "(a)", 1)"#, for: track), "a")
    }

    func testVirtualTagSplitOutOfRangeAndNonFiniteIndex() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "-1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "nan")"#, for: track), "a")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", "-inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", 1)"#, for: track), "b")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"split("a,b,c", ",", -1)"#, for: track), "c")
    }

    func testVirtualTagSubstrBoundsAndLengthOverflow() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")

        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "1e30")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1000000000000000000000000000000)"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "nan")"#, for: track), "abc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "inf")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", "-inf")"#, for: track), "abc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, 9223372036854774784)"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "1e30")"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "nan")"#, for: track), "")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", 1, "inf")"#, for: track), "bc")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: #"substr("abc", -5, 2)"#, for: track), "ab")

        // Verify start + length overflow is prevented even when start >= 1024 and length == 9223372036854774784.
        let longText = String(repeating: "x", count: 1024) + "yz"
        let longExpr = "substr(\"\(longText)\", 1024, 9223372036854774784)"
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: longExpr, for: track), "yz")
    }

    func testVirtualTagDeepNestingReturnsErrorWithoutStackOverflow() throws {
        let track = Track(filePath: "/music/test.flac", title: "Hello World")
        let deepParens = String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500)

        XCTAssertThrowsError(try virtualTagEngine.evaluate(expression: deepParens, for: track))
        if case .success = virtualTagEngine.validate(expression: deepParens) {
            XCTFail("Expected deeply nested parentheses to fail validation")
        }

        let def = VirtualTagDefinition(key: "deep", displayName: "Deep", expression: deepParens)
        XCTAssertEqual(virtualTagEngine.evaluate(definition: def, for: track), "")

        let deepUnary = String(repeating: "!", count: 500) + "true"
        XCTAssertThrowsError(try virtualTagEngine.evaluate(expression: deepUnary, for: track))

        // Flat binary chains remain valid and must not hit nesting-depth limits.
        let longFlatChain = Array(repeating: "1", count: 150).joined(separator: " + ")
        XCTAssertEqual(try virtualTagEngine.evaluate(expression: longFlatChain, for: track), "150")
    }

    func testAutoDJWeightedMixExtremeWeightsAndCountNeverOverflow() {
        let engine = AutoDJEngine()
        var s1 = WeightedMixSource(kind: .builtInRule(.fiveStarFavorites), weightPercent: 50)
        var s2 = WeightedMixSource(kind: .builtInRule(.recentlyAdded), weightPercent: 50)
        s1.weightPercent = Int.max
        s2.weightPercent = Int.max
        let preset = WeightedMixPreset(name: "Extreme", sources: [s1, s2])
        let t1 = Track(filePath: "/music/a.flac", title: "A", artists: ["Artist A"])
        let t2 = Track(filePath: "/music/b.flac", title: "B", artists: ["Artist B"])
        let pools: [UUID: (label: String, isAvailable: Bool, tracks: [Track])] = [
            s1.id: ("One", true, [t1]),
            s2.id: ("Two", true, [t2])
        ]

        let result = engine.generateWeightedMix(
            preset: preset,
            rules: .default,
            sourcePools: pools,
            count: 2,
            randomSeed: 7
        )
        XCTAssertEqual(result.tracks.count, 2)

        let hugeCountResult = engine.generateWeightedMix(
            preset: preset,
            rules: .default,
            sourcePools: pools,
            count: Int.max,
            randomSeed: 7
        )
        XCTAssertEqual(hugeCountResult.tracks.count, 2)
    }

    func testAlbumSessionPlannerExtremeAndNonFiniteDurationsNeverTrap() {
        let entries = [
            AlbumSessionEntry(trackID: UUID(), durationSeconds: 1e30),
            AlbumSessionEntry(trackID: UUID(), durationSeconds: .greatestFiniteMagnitude),
            AlbumSessionEntry(trackID: UUID(), durationSeconds: .infinity),
            AlbumSessionEntry(trackID: UUID(), durationSeconds: .nan)
        ]

        for medium in AlbumSideMedium.allCases {
            let plan = AlbumSessionPlanner.plan(entries: entries, medium: medium)
            XCTAssertFalse(plan.sides.isEmpty)
        }

        let bounds = AlbumSessionPlanner.partitionFitting(
            durations: [1e30, .infinity, .nan, -50.0],
            capacity: AlbumSideMedium.vinylMaxSideSeconds,
            minimumSides: 2
        )
        XCTAssertEqual(bounds.count, 4)
    }

    func testStudioThemeAndLayoutDecodeValidatedRejectsMalformedJSON() {
        let samples: [Data] = [
            Data([0x7B, 0x22, 0xFF, 0xFE, 0x22, 0x3A, 0x31, 0x7D]),
            Data("{\"ki\nnd\":\"sonokeeptheme\"}".utf8),
            Data("{\"ki\u{0}nd\":\"sonokeeplayout\"}".utf8),
            Data("{\"\\uZZis\":1,\"kind\":\"sonokeeplayout\"}".utf8),
            Data("{\"\\x\":1}".utf8)
        ]
        for sample in samples {
            XCTAssertThrowsError(try StudioThemeDocument.decodeValidated(from: sample))
            XCTAssertThrowsError(try StudioLayoutDocument.decodeValidated(from: sample))
        }
    }

    func testPhysicalShelfImportJSONRejectsMalformedJSON() {
        let samples: [Data] = [
            Data([0x7B, 0x22, 0xFF, 0xFE, 0x22, 0x3A, 0x31, 0x7D]),
            Data("{\"ed\nitions\":[]}".utf8),
            Data("{\"ed\u{0}itions\":[]}".utf8),
            Data("{\"\\uZZZZ\":1}".utf8)
        ]
        for sample in samples {
            XCTAssertThrowsError(try PhysicalShelfExporter.importJSON(sample))
        }
    }
}
