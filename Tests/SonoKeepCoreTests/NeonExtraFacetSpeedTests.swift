import Foundation
import XCTest
@testable import SonoKeepCore

final class NeonExtraFacetSpeedTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-NeonExtraFacet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// Reference in-memory calculation matching `AppState.extraValues` in `ExtraFacetPane`.
    private func referenceExtraFacetValues(
        fieldKey: String,
        tracks: [Track],
        virtualTags: [VirtualTagDefinition],
        sourceID: UUID?
    ) -> [String] {
        let name = String(fieldKey.split(separator: ":", maxSplits: 1).last ?? "")
        var distinct = Set<String>()
        for track in tracks {
            if let sourceID, track.sourceID != sourceID { continue }
            if fieldKey.hasPrefix("virtual:"), let def = virtualTags.first(where: { $0.key == name }) {
                distinct.insert(VirtualTagEngine.shared.evaluate(definition: def, for: track))
            } else if let vals = track.customFields[name] {
                distinct.formUnion(vals)
            }
        }
        return distinct.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func testFetchDistinctExtraFacetValuesMatchesInMemoryEvaluationExactly() async throws {
        let dbURL = tempDir.appendingPathComponent("extra-facets-parity.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        let sourceA = UUID()
        let sourceB = UUID()
        try await db.upsertSource(LibrarySource(id: sourceA, name: "Archive A", rootPath: "/Music/A"))
        try await db.upsertSource(LibrarySource(id: sourceB, name: "Archive B", rootPath: "/Music/B"))

        var t1 = Track(
            sourceID: sourceA,
            filePath: "/Music/A/01.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            bitrateKbps: 2800,
            durationSeconds: 310,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 14,
            artworkHash: "art-1",
            hasFrontCover: true,
            lyricsPlain: "So what lyrics",
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            year: 1959,
            recordLabel: "Columbia",
            customFields: ["pressing": ["Japan First", "Six-Eye Mono"]],
            rating: 100,
            playCount: 12,
            isLoved: true
        )
        t1.cueStartSeconds = 10
        t1.cueEndSeconds = 250

        let t2 = Track(
            sourceID: sourceA,
            filePath: "/Music/A/02.dsf",
            format: .dsf,
            sampleRate: 2_822_400,
            bitDepth: 1,
            bitrateKbps: 5644,
            durationSeconds: 420,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 11,
            title: "Allegro",
            artists: ["Berlin Philharmonic"],
            album: "Beethoven 9",
            albumArtists: [],
            genres: ["Classical"],
            year: 1977,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9",
            customFields: ["pressing": ["japan first", "SACD"]],
            rating: 60,
            playCount: 1
        )

        let t3 = Track(
            sourceID: sourceB,
            filePath: "/Music/B/03.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            bitrateKbps: 320,
            durationSeconds: 185,
            isLossless: false,
            isHiRes: false,
            dynamicRangeDR: 7,
            title: "",
            artists: ["Broadcast"],
            album: "Tender Buttons",
            albumArtists: ["Broadcast"],
            genres: ["Electronic"],
            year: 2005,
            customFields: ["pressing": ["UK Warp"], "fallback_key": ["FallbackHit"]],
            rating: 0,
            playCount: 0
        )

        let t4 = Track(
            sourceID: sourceB,
            filePath: "/Music/B/04.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            bitrateKbps: 128,
            durationSeconds: 120,
            isLossless: false,
            isHiRes: false,
            title: "Demo",
            artists: [],
            album: "Unlisted",
            albumArtists: [],
            genres: [],
            year: nil,
            rating: 0,
            playCount: 0
        )

        try await db.upsertTracks([t1, t2, t3, t4])
        let allTracks = try await db.fetchAllTracks()

        let extraVirtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns + [
            VirtualTagDefinition(
                key: "pressing_dr",
                displayName: "Pressing + DR",
                expression: "concat(if(has_lyrics, \"L\", \"N\"), \"|\", if(has_artwork, \"A\", \"-\"), \"|\", if(dr >= 12, \"HiDR\", \"LoDR\"), \"|\", custom(\"pressing\"))"
            ),
            VirtualTagDefinition(
                key: "cue_len",
                displayName: "Cue Length Bucket",
                expression: "if(duration >= 300, \"Long\", \"Short\")"
            ),
            VirtualTagDefinition(
                key: "constant_tag",
                displayName: "Constant",
                expression: "\"ConstantValue\""
            ),
            VirtualTagDefinition(
                key: "broken_tag",
                displayName: "Broken",
                expression: "if(year > 0,"
            ),
        ]

        let fieldKeys: [String] = [
            "custom:pressing",
            "pressing",
            "custom:missing_field",
            "virtual:fallback_key",
            "virtual:decade",
            "virtual:hi_res",
            "virtual:quality_tier",
            "virtual:display_artist",
            "virtual:classical_work_key",
            "virtual:play_status",
            "virtual:pressing_dr",
            "virtual:cue_len",
            "virtual:constant_tag",
            "virtual:broken_tag",
        ]

        let sourceScopes: [UUID?] = [nil, sourceA, sourceB, UUID()]
        for sourceID in sourceScopes {
            for fieldKey in fieldKeys {
                let expected = referenceExtraFacetValues(
                    fieldKey: fieldKey,
                    tracks: allTracks,
                    virtualTags: extraVirtualTags,
                    sourceID: sourceID
                )
                let actual = try await db.fetchDistinctExtraFacetValues(
                    fieldKey: fieldKey,
                    virtualTags: extraVirtualTags,
                    sourceID: sourceID
                )
                XCTAssertEqual(
                    actual,
                    expected,
                    "Mismatch for fieldKey=\(fieldKey), sourceID=\(sourceID?.uuidString ?? "all")"
                )
            }
        }
    }
}
