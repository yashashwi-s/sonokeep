import Foundation
import SonoKeepCore
import UIKit
import XCTest
@testable import SonoKeep

/// Wave 2 UI redraw, song picker, Sound Map scan candidate, and catalog artwork cache regressions.
@MainActor
final class MobileNeonWave2Tests: XCTestCase {
    private nonisolated static func makeTrack(
        index: Int,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        format: AudioFormat = .flac,
        isOffline: Bool = false,
        isCorrupt: Bool = false,
        isSkippedInAutomation: Bool = false
    ) -> Track {
        Track(
            filePath: "/Music/Artist_\(index / 20)/Album_\(index / 5)/\(index).flac",
            isOffline: isOffline,
            dateAdded: Date(timeIntervalSince1970: Double(index) * 60),
            isCorrupt: isCorrupt,
            format: format,
            durationSeconds: 180,
            isLossless: format.isLossless,
            title: title ?? "Song \(index)",
            artists: [artist ?? "Artist \(index / 20)"],
            album: album ?? "Album \(index / 5)",
            trackNumber: (index % 10) + 1,
            isSkippedInAutomation: isSkippedInAutomation
        )
    }

    private nonisolated static func makeSoundMap(for tracks: [Track], mappedIndices: Range<Int>) -> SoundMap {
        var rows = mappedIndices.map { index in
            MapRow(trackID: tracks[index].id, vector: nil)
        }
        rows.sort { a, b in
            withUnsafeBytes(of: a.trackID.uuid) { ab in
                withUnsafeBytes(of: b.trackID.uuid) { bb in
                    for byteIndex in 0..<16 {
                        if ab[byteIndex] != bb[byteIndex] {
                            return ab[byteIndex] < bb[byteIndex]
                        }
                    }
                    return false
                }
            }
        }
        let axis = SoundMapAxisDescriptor(
            label: "Brightness",
            varianceRetained: 0.5,
            brightnessCorrelation: 1.0,
            energyCorrelation: 0.0,
            dominantLoadings: []
        )
        let basis = MapBasis(
            activeColumns: [12, 22],
            columnMeans: [0, 0],
            columnStdDevs: [1, 1],
            standardizedRecenterMeans: [0, 0],
            columnWeights: [1, 1],
            useLogCentroidColumn: false,
            pc1Vector: [1, 0],
            pc2Vector: [0, 1],
            rank: 2,
            origin: SIMD2<Float>(0, 0),
            scale: 1,
            totalVarianceRetained: 1,
            xAxis: axis,
            yAxis: axis,
            isLiteralBrightnessEnergy: true
        )
        return SoundMap(
            basis: basis,
            rows: rows,
            positions: [SIMD2<Float>](repeating: SIMD2<Float>(0.5, 0.5), count: rows.count),
            coverage: SoundMapCoverage(
                totalTracks: tracks.count,
                measuredCount: rows.count,
                provisionalCount: 0,
                staleCount: 0,
                unmappedCount: tracks.count - rows.count
            ),
            gridDimension: SoundMap.defaultGridDimension,
            cellCounts: [],
            smoothedDensity: [],
            cellOffsets: [],
            cellRowIndices: [],
            contours: [],
            peakCellIndex: nil,
            peakCellCount: 0
        )
    }

    func testSoundMapChooserFilteringMatchesLegacyAndSupportsDiacritics() throws {
        var tracks: [Track] = (0..<200).map { index in
            Self.makeTrack(
                index: index,
                isOffline: index % 11 == 0,
                isCorrupt: index % 17 == 0,
                isSkippedInAutomation: index % 13 == 0
            )
        }
        let bjork = Self.makeTrack(
            index: 900,
            title: "Jóga",
            artist: "Björk",
            album: "Homogenic",
            format: .alac
        )
        let bjorkOffline = Self.makeTrack(
            index: 901,
            title: "Bachelorette",
            artist: "Björk",
            album: "Homogenic",
            isOffline: true
        )
        let bjorkUsed = Self.makeTrack(
            index: 902,
            title: "Hunter",
            artist: "Björk",
            album: "Homogenic"
        )
        tracks.append(contentsOf: [bjork, bjorkOffline, bjorkUsed])

        let usedIDs: Set<UUID> = [tracks[1].id, tracks[4].id, bjorkUsed.id]

        for query in ["", "bjork", "joga", "ALAC", "Song 42", "no-such-track"] {
            let legacyEligible = tracks.filter {
                !usedIDs.contains($0.id) && !$0.isSkippedInAutomation && !$0.isOffline && !$0.isCorrupt
            }
            let expected = legacyEligible.filter {
                query.isEmpty
                    || $0.displayTitle.localizedStandardContains(query)
                    || $0.artistDisplay.localizedStandardContains(query)
                    || $0.album.localizedStandardContains(query)
                    || $0.format.displayName.localizedStandardContains(query)
            }

            let actual = try XCTUnwrap(
                MobileSongPickerSheet.filterResults(
                    tracks: tracks,
                    suggestions: [],
                    excludedTrackIDs: usedIDs,
                    includeTrack: { MobileSoundMap.isChooserEligibleTrack($0) },
                    query: query
                )
            )
            XCTAssertEqual(actual.tracks.map(\.id), expected.map(\.id), "Mismatch for query '\(query)'")
        }

        let bjorkResult = try XCTUnwrap(
            MobileSongPickerSheet.filterResults(
                tracks: tracks,
                suggestions: [],
                excludedTrackIDs: usedIDs,
                includeTrack: { MobileSoundMap.isChooserEligibleTrack($0) },
                query: "bjork"
            )
        )
        XCTAssertEqual(bjorkResult.tracks.map(\.id), [bjork.id])
    }

    func testSongPickerEmptyQueryFastPathAndExcludedTrackID() throws {
        let tracks = (0..<50).map { Self.makeTrack(index: $0) }
        let suggestion = MobileSongPickerSheet.Suggestion(track: tracks[3], note: "High confidence")

        // Unfiltered empty-query fast path returns every track and suggestion in order.
        let unfiltered = try XCTUnwrap(
            MobileSongPickerSheet.filterResults(
                tracks: tracks,
                suggestions: [suggestion],
                query: ""
            )
        )
        XCTAssertEqual(unfiltered.tracks.map(\.id), tracks.map(\.id))
        XCTAssertEqual(unfiltered.suggestions.map(\.id), [tracks[3].id])

        // Single excludedTrackID omits only that track.
        let excludedID = tracks[7].id
        let filtered = try XCTUnwrap(
            MobileSongPickerSheet.filterResults(
                tracks: tracks,
                suggestions: [suggestion],
                excludedTrackID: excludedID,
                query: ""
            )
        )
        XCTAssertEqual(filtered.tracks.count, tracks.count - 1)
        XCTAssertFalse(filtered.tracks.contains(where: { $0.id == excludedID }))
    }

    func testSongPickerSearchTaskIDChangesWhenTracksVersionChangesWithSameCount() {
        let tracks = (0..<10).map { Self.makeTrack(index: $0) }
        let idV1 = MobileSongPickerSheet.searchTaskID(
            query: "song",
            tracksVersion: 1,
            tracks: tracks
        )
        let idV2 = MobileSongPickerSheet.searchTaskID(
            query: "song",
            tracksVersion: 2,
            tracks: tracks
        )
        XCTAssertNotEqual(idV1, idV2)
        XCTAssertEqual(idV1.trackCount, idV2.trackCount)
        XCTAssertEqual(idV1, MobileSongPickerSheet.searchTaskID(query: "song", tracksVersion: 1, tracks: tracks))
    }

    func testSongPickerCancellationStopsEarlyAndReturnsNil() {
        let tracks = (0..<2_000).map { Self.makeTrack(index: $0) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var predicateCalls = 0
            var cancelChecks = 0

            func incrementPredicate() {
                lock.lock()
                predicateCalls += 1
                lock.unlock()
            }

            func checkCancelled(after limit: Int) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                cancelChecks += 1
                return cancelChecks > limit
            }
        }

        let counter = Counter()
        let result = MobileSongPickerSheet.filterResults(
            tracks: tracks,
            suggestions: [],
            includeTrack: { _ in
                counter.incrementPredicate()
                return true
            },
            query: "Song",
            isCancelled: { counter.checkCancelled(after: 2) }
        )

        XCTAssertNil(result)
        // Must exit early instead of iterating all 2,000 tracks.
        XCTAssertLessThan(counter.predicateCalls, 600)
    }

    func testSoundMapScanCandidatesMatchesLegacyOrderAndPromotesActiveTrack() {
        let tracks = (0..<300).map { Self.makeTrack(index: $0) }
        let map = Self.makeSoundMap(for: tracks, mappedIndices: 0..<150)

        let cases: [(name: String, map: SoundMap?, activeID: UUID?)] = [
            ("unmapped active", map, tracks[250].id),
            ("already mapped active", map, tracks[10].id),
            ("no active", map, nil),
            ("no map with active", nil, tracks[299].id),
            ("no map no active", nil, nil)
        ]

        for testCase in cases {
            let legacy = tracks
                .filter { testCase.map?.rowIndex(for: $0.id) == nil }
                .sorted { $0.id == testCase.activeID && $1.id != testCase.activeID }
            let optimized = MobileSoundMap.scanCandidates(
                tracks: tracks,
                map: testCase.map,
                activeTrackID: testCase.activeID
            )
            XCTAssertEqual(optimized.map(\.id), legacy.map(\.id), testCase.name)
        }
    }

    func testCatalogSleevePathOnlyCoverHitsSynchronousMemoryCache() async throws {
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("neon-wave2-artwork-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let cache = MobileArtworkCache(cacheDirectory: cacheDir)
        let fakePath = "/Music/PathOnly/01 Track.flac"
        let pathHash = MobileArtworkCache.pathCacheHash(for: fakePath)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let pngData = renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        _ = cache.storeArtworkData(pngData, hash: pathHash)

        // Warm memory cache using nil artworkHash + trackFilePath, matching MobileCatalogSleeveView.loadImage.
        let loaded = await cache.loadImage(artworkHash: nil, trackFilePath: fakePath, maxPixelSize: 160)
        XCTAssertNotNil(loaded)

        // With trackFilePath forwarded (the fix in MobileCatalogSleeveView), synchronous memory lookup hits.
        XCTAssertNotNil(cache.cachedImage(forHash: nil, trackFilePath: fakePath, maxPixelSize: 160))
        // Without trackFilePath (the prior bug), synchronous lookup missed and forced an async reload + flicker.
        XCTAssertNil(cache.cachedImage(forHash: nil, maxPixelSize: 160))
    }
}
