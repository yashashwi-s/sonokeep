import CoreGraphics
import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

final class WaveMFoundationTests: XCTestCase {

    // MARK: - Deterministic Fixture Helpers

    private func deterministicUUID(_ index: UInt32) -> UUID {
        let b0 = UInt8((index >> 24) & 0xFF)
        let b1 = UInt8((index >> 16) & 0xFF)
        let b2 = UInt8((index >> 8) & 0xFF)
        let b3 = UInt8(index & 0xFF)
        return UUID(uuid: (
            0x53, 0x4F, 0x4E, 0x4F,
            0x00, 0x01, 0x40, 0x00,
            0x80, 0x00, 0x00, 0x00,
            b0, b1, b2, b3
        ))
    }

    private func makeVector(
        timbreBase: Float,
        brightness: Float,
        energy: Float,
        flux: Float = 0.25,
        seed: Int = 0
    ) -> SonicFeatureVector {
        var raw = [Float](repeating: 0.0, count: 24)
        for i in 0..<12 {
            raw[i] = timbreBase + Float((i + seed) % 5) * 0.08 + Float(i) * 0.015
        }
        raw[12] = max(0.01, brightness)
        raw[13] = max(0.01, brightness * 0.85)
        raw[14] = 0.15 + Float(seed % 4) * 0.05
        raw[15] = 0.10 + brightness * 0.3
        raw[16] = 0.20 + energy * 0.1
        raw[17] = max(0.01, 0.5 - brightness * 0.3)
        raw[18] = 0.30
        raw[19] = 0.25 + brightness * 0.2
        raw[20] = 0.10 + brightness * 0.4
        raw[21] = flux
        raw[22] = max(0.01, energy)
        raw[23] = 0.50 // Excluded fallback tempo slot
        return SonicFeatureVector(rawValues: raw)
    }

    private func makeRGBAImage(
        width: Int,
        height: Int,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let p = pixel(x, y)
                bytes[offset] = p.0
                bytes[offset + 1] = p.1
                bytes[offset + 2] = p.2
                bytes[offset + 3] = p.3
            }
        }
        return bytes
    }

    // MARK: - 1. Shared Selection & Routing Contracts

    func testMusicSelectionAndWorkspaceRouteCodableAndValueSemantics() throws {
        let libID = deterministicUUID(1)
        let trackID = deterministicUUID(2)
        let editionID = deterministicUUID(3)
        let selection = MusicSelection(
            libraryID: libID,
            trackID: trackID,
            mediaRange: 12.5..<28.25,
            editionID: editionID
        )
        XCTAssertTrue(selection.hasValidMediaRange)
        XCTAssertEqual(selection.durationSeconds ?? -1, 15.75, accuracy: 1e-9)

        let draft = RouteDraft(
            orderedIDs: [deterministicUUID(10), deterministicUUID(11)],
            pinnedIndices: [0],
            generation: 7
        )
        let route = WorkspaceRoute(
            surface: .rehearsal,
            selection: selection,
            draft: draft,
            revision: 3
        )
        let encoded = try JSONEncoder().encode(route)
        let decoded = try JSONDecoder().decode(WorkspaceRoute.self, from: encoded)
        XCTAssertEqual(decoded, route)
        XCTAssertEqual(MusicSurface.allCases, [.map, .bench, .lines, .rehearsal])
        XCTAssertEqual(RouteCommit.savePlaylist(name: "Late Set"), RouteCommit.savePlaylist(name: "Late Set"))
        XCTAssertNotEqual(RouteCommit.play, RouteCommit.append)
    }

    // MARK: - 2. Sound Map: Sign Stability, Degenerate Covariance, Duplicates, Missing Data & Contours

    func testSoundMapSignResolutionDeterminismAcrossPermutationsAndLockedBasis() throws {
        var rows: [MapRow] = []
        for i in 0..<24 {
            let b = Float(i % 6) / 5.0 * 0.8 + 0.1
            let e = Float(i / 6) / 3.0 * 0.8 + 0.1
            let vec = makeVector(timbreBase: 0.1 + b * 0.4, brightness: b, energy: e, seed: i)
            let key = HarmonicKey.allKeys[i % HarmonicKey.allKeys.count]
            let profile = HarmonicTrackProfile(
                trackID: deterministicUUID(UInt32(100 + i)),
                key: key,
                keyConfidence: 0.9,
                bpm: 85.0 + Double(i) * 2.0,
                bpmConfidence: 0.9,
                energy: Double(e)
            )
            rows.append(
                MapRow(
                    trackID: deterministicUUID(UInt32(100 + i)),
                    vector: vec,
                    provenance: .measured,
                    dynamicRangeDR: 8.0 + Double(i % 7),
                    centroidHz: 600.0 + Double(b) * 4_000.0,
                    tiltDBPerOctave: -3.5 + Double(b) * 2.0,
                    harmonicProfile: profile,
                    artistKey: "artist-\(i % 4)"
                )
            )
        }

        let mapA = try SoundMapBuilder.build(rows, basis: nil)
        let mapB = try SoundMapBuilder.build(Array(rows.reversed()), basis: nil)

        // Exact determinism across input ordering: zero sign flips!
        XCTAssertEqual(mapA.basis, mapB.basis)
        XCTAssertEqual(mapA.positions, mapB.positions)
        XCTAssertEqual(mapA.rows.map(\.trackID), mapB.rows.map(\.trackID))
        XCTAssertEqual(mapA.basis.rank, 2)
        XCTAssertTrue(mapA.basis.useLogCentroidColumn)
        XCTAssertGreaterThan(mapA.basis.totalVarianceRetained, 0.5)
        XCTAssertEqual(mapA.coverage.measuredCount, 24)
        XCTAssertEqual(mapA.coverage.totalTracks, 24)

        // Brightness correlation check for axis label contract (>= 0.55 -> "brighter →", else "PC1").
        if abs(mapA.basis.xAxis.brightnessCorrelation) >= 0.55 {
            XCTAssertEqual(mapA.basis.xAxis.label, "brighter →")
            XCTAssertGreaterThan(mapA.basis.xAxis.brightnessCorrelation, 0.0)
        } else {
            XCTAssertEqual(mapA.basis.xAxis.label, "PC1")
        }

        // Locked session basis projects the same rows to identical coordinates and accepts an added row stably.
        let extraID = deterministicUUID(999)
        let extraRow = MapRow(
            trackID: extraID,
            vector: makeVector(timbreBase: 0.3, brightness: 0.5, energy: 0.5, seed: 3),
            provenance: .measured,
            centroidHz: 2_200.0
        )
        let extended = try SoundMapBuilder.build(rows + [extraRow], basis: mapA.basis)
        XCTAssertEqual(extended.basis, mapA.basis)
        for row in mapA.rows {
            let idxOld = try XCTUnwrap(mapA.rowIndex(for: row.trackID))
            let idxNew = try XCTUnwrap(extended.rowIndex(for: row.trackID))
            XCTAssertEqual(mapA.positions[idxOld].x, extended.positions[idxNew].x, accuracy: 1e-5)
            XCTAssertEqual(mapA.positions[idxOld].y, extended.positions[idxNew].y, accuracy: 1e-5)
        }
        XCTAssertNotNil(extended.rowIndex(for: extraID))
    }

    func testSoundMapDegenerateCovarianceDuplicatesMissingDataAndNoCoverage() throws {
        // 1. No coverage throws cleanly.
        let unmappedOnly = [
            MapRow(trackID: deterministicUUID(1), vector: nil, provenance: .unmapped),
            MapRow(trackID: deterministicUUID(2), vector: makeVector(timbreBase: 0.2, brightness: 0.5, energy: 0.5), provenance: .stale)
        ]
        XCTAssertThrowsError(try SoundMapBuilder.build(unmappedOnly, basis: nil)) { error in
            XCTAssertEqual(error as? SoundMapError, .noCoverage)
        }

        // 2. Identical tracks -> rank 0, never spread into an artificial cloud!
        let identicalVec = makeVector(timbreBase: 0.4, brightness: 0.5, energy: 0.5, seed: 1)
        let identicalRows = (0..<6).map { i in
            MapRow(trackID: deterministicUUID(UInt32(20 + i)), vector: identicalVec, provenance: .measured)
        }
        let stackMap = try SoundMapBuilder.build(identicalRows, basis: nil)
        XCTAssertEqual(stackMap.basis.rank, 0)
        for pos in stackMap.positions {
            XCTAssertEqual(pos.x, 0.5, accuracy: 1e-6)
            XCTAssertEqual(pos.y, 0.5, accuracy: 1e-6)
        }

        // 3. Exact ID duplicates + stale + provisional + missing columns (<20% observations dropped).
        let dupID = deterministicUUID(50)
        let provisionalDup = MapRow(
            trackID: dupID,
            vector: makeVector(timbreBase: 0.1, brightness: 0.2, energy: 0.3, seed: 0),
            provenance: .provisional
        )
        let measuredDup = MapRow(
            trackID: dupID,
            vector: makeVector(timbreBase: 0.1, brightness: 0.2, energy: 0.3, seed: 0),
            provenance: .measured,
            dynamicRangeDR: 12.0
        )
        let otherRows = (1...9).map { (i: Int) -> MapRow in
            let timbreBase: Float = 0.1 + Float(i) * 0.05
            let brightness: Float = Float(i) * 0.08 + 0.1
            let energy: Float = Float(10 - i) * 0.08 + 0.1
            return MapRow(
                trackID: deterministicUUID(UInt32(50 + i)),
                vector: makeVector(timbreBase: timbreBase, brightness: brightness, energy: energy, seed: i),
                provenance: i <= 5 ? .measured : .provisional,
                // Only 1 of 10 rows has DR (<20%), so DR column must be dropped cleanly without NaN.
                dynamicRangeDR: nil
            )
        }
        let staleRow = MapRow(trackID: deterministicUUID(70), vector: identicalVec, provenance: .stale)
        let unmappedRow = MapRow(trackID: deterministicUUID(71), vector: nil, provenance: .unmapped)

        let mixedMap = try SoundMapBuilder.build(
            [provisionalDup, measuredDup, staleRow, unmappedRow] + otherRows,
            basis: nil
        )
        XCTAssertEqual(mixedMap.rows.count, 10)
        XCTAssertEqual(mixedMap.coverage.totalTracks, 12)
        XCTAssertEqual(mixedMap.coverage.measuredCount, 6) // dup resolved to measured + 5 others
        XCTAssertEqual(mixedMap.coverage.provisionalCount, 4)
        XCTAssertEqual(mixedMap.coverage.staleCount, 1)
        XCTAssertEqual(mixedMap.coverage.unmappedCount, 1)
        XCTAssertEqual(
            mixedMap.coverage.measuredCount + mixedMap.coverage.provisionalCount + mixedMap.coverage.staleCount + mixedMap.coverage.unmappedCount,
            mixedMap.coverage.totalTracks
        )
        XCTAssertFalse(mixedMap.basis.activeColumns.contains(23), "DR column with <20% observations must be dropped")
        XCTAssertTrue(mixedMap.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    func testMarchingSquaresAsymptoticSaddleDeciderAndSpectralTilt() throws {
        // Test mask == 5 saddle (v00 = 2, v11 = 2, v10 = 0, v01 = 0) -> saddle value = (4 - 0)/(4 - 0) = 1.0.
        // At level 0.5 (< saddle 1.0): connects diagonal 00-11 (edges 3-2 and 0-1).
        // At level 1.5 (> saddle 1.0): separates diagonal 00-11 (edges 3-0 and 1-2).
        let field: [Float] = [
            2.0, 0.0,
            0.0, 2.0
        ]
        let connected = SoundMapBuilder.marchingSquaresPolylines(field: field, dimension: 2, level: 0.5)
        let separated = SoundMapBuilder.marchingSquaresPolylines(field: field, dimension: 2, level: 1.5)
        XCTAssertEqual(connected.segmentCount, 2)
        XCTAssertEqual(separated.segmentCount, 2)
        XCTAssertNotEqual(connected.polylines, separated.polylines)

        // Verify MapMeasurementRecord.computeSpectralTilt against an exact -1.5 dB/octave linear slope.
        var ltas = [Double](repeating: MasterFingerprint.levelFloorDB, count: ThirdOctaveBands.count)
        for idx in ThirdOctaveBands.indices(from: 125.0, through: 8_000.0) {
            ltas[idx] = -20.0 - 1.5 * ThirdOctaveBands.octavesFromReference(index: idx)
        }
        let tilt = MapMeasurementRecord.computeSpectralTilt(ltasThirdOctaveDB: ltas, sampleRate: 44_100.0)
        XCTAssertEqual(try XCTUnwrap(tilt), -1.5, accuracy: 1e-6)

        // Fewer than 6 valid bands must return nil.
        var sparse = [Double](repeating: MasterFingerprint.levelFloorDB, count: ThirdOctaveBands.count)
        for idx in 10..<14 { sparse[idx] = -18.0 }
        XCTAssertNil(MapMeasurementRecord.computeSpectralTilt(ltasThirdOctaveDB: sparse, sampleRate: 44_100.0))
    }

    // MARK: - 3. Pencil Route: Exhaustive Oracle, Tie-Breaking, Self-Crossings, Holes & Invalid Pins

    private func buildSyntheticSoundMap(positions: [(UUID, SIMD2<Float>, SonicFeatureVector, HarmonicTrackProfile, String, Bool)]) -> SoundMap {
        let sorted = positions.sorted { compareUUIDBytes($0.0, $1.0) < 0 }
        let g = SoundMap.defaultGridDimension
        let rows = sorted.map { item in
            MapRow(
                trackID: item.0,
                vector: item.2,
                provenance: .measured,
                isAvailable: item.5,
                harmonicProfile: item.3,
                artistKey: item.4
            )
        }
        let pts = sorted.map(\.1)
        var counts = [Int](repeating: 0, count: g * g)
        var rowCells = [Int](repeating: 0, count: rows.count)
        for (idx, p) in pts.enumerated() {
            let cx = max(0, min(g - 1, Int(floor(Double(p.x) * Double(g)))))
            let cy = max(0, min(g - 1, Int(floor(Double(p.y) * Double(g)))))
            let cell = cy * g + cx
            rowCells[idx] = cell
            counts[cell] += 1
        }
        var offsets = [Int](repeating: 0, count: g * g + 1)
        var run = 0
        for c in 0..<(g * g) {
            offsets[c] = run
            run += counts[c]
        }
        offsets[g * g] = run
        var cursor = Array(offsets.prefix(g * g))
        var cellRows = [Int](repeating: 0, count: rows.count)
        for idx in 0..<rows.count {
            let c = rowCells[idx]
            cellRows[cursor[c]] = idx
            cursor[c] += 1
        }
        let emptyAxis = SoundMapAxisDescriptor(label: "PC1", varianceRetained: 0.5, brightnessCorrelation: 0, energyCorrelation: 0, dominantLoadings: [])
        let basis = MapBasis(
            activeColumns: [0, 1],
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
            totalVarianceRetained: 1.0,
            xAxis: emptyAxis,
            yAxis: emptyAxis
        )
        return SoundMap(
            basis: basis,
            rows: rows,
            positions: pts,
            coverage: SoundMapCoverage(totalTracks: rows.count, measuredCount: rows.count, provisionalCount: 0, staleCount: 0, unmappedCount: 0),
            gridDimension: g,
            cellCounts: counts,
            smoothedDensity: SoundMapBuilder.separableDensityBlur(cellCounts: counts, dimension: g),
            cellOffsets: offsets,
            cellRowIndices: cellRows,
            contours: [],
            peakCellIndex: nil,
            peakCellCount: 0
        )
    }

    func testPencilRouteMatchesExhaustiveTinyOracleAndResolvesTiesByUUIDOrder() throws {
        let id1 = deterministicUUID(1)
        let id2 = deterministicUUID(2)
        let id3 = deterministicUUID(3)
        let id4 = deterministicUUID(4)
        let id5 = deterministicUUID(5)
        let id6 = deterministicUUID(6)

        let vA = makeVector(timbreBase: 0.2, brightness: 0.2, energy: 0.3, seed: 1)
        let vB = makeVector(timbreBase: 0.22, brightness: 0.25, energy: 0.35, seed: 1)
        let vClash = makeVector(timbreBase: 0.9, brightness: 0.9, energy: 0.9, seed: 4)

        let items: [(UUID, SIMD2<Float>, SonicFeatureVector, HarmonicTrackProfile, String, Bool)] = [
            (id1, SIMD2<Float>(0.20, 0.50), vA, HarmonicTrackProfile(trackID: id1, key: HarmonicKey.parse("8A"), bpm: 120), "alpha", true),
            (id2, SIMD2<Float>(0.20, 0.50), vA, HarmonicTrackProfile(trackID: id2, key: HarmonicKey.parse("8A"), bpm: 120), "alpha", true), // exact coincident tie with id1
            (id3, SIMD2<Float>(0.30, 0.50), vB, HarmonicTrackProfile(trackID: id3, key: HarmonicKey.parse("9A"), bpm: 121), "beta", true),
            (id4, SIMD2<Float>(0.30, 0.50), vClash, HarmonicTrackProfile(trackID: id4, key: HarmonicKey.parse("3B"), bpm: 165), "alpha", true),
            (id5, SIMD2<Float>(0.40, 0.50), vB, HarmonicTrackProfile(trackID: id5, key: HarmonicKey.parse("9A"), bpm: 122), "gamma", true),
            (id6, SIMD2<Float>(0.40, 0.50), vClash, HarmonicTrackProfile(trackID: id6, key: HarmonicKey.parse("2B"), bpm: 70), "beta", true),
        ]
        let map = buildSyntheticSoundMap(positions: items)
        let stroke = [SIMD2<Float>(0.20, 0.50), SIMD2<Float>(0.40, 0.50)]
        let corridor = PencilRoute.defaultCorridorRadius

        let solution = try PencilRoute.solve(stroke: stroke, stops: 3, pins: [:], in: map, corridorRadius: corridor)
        XCTAssertEqual(solution.draft.orderedIDs, [id1, id3, id5], "Exact coincident tie breaks to lower UUID id1, then smooth harmonic/timbre neighbors id3 -> id5")
        XCTAssertTrue(solution.holeIndices.isEmpty)
        XCTAssertEqual(solution.transitions.count, 2)
        XCTAssertFalse(solution.transitions[0].isCompatibilityUnknown)

        // Exhaustive oracle over all distinct 3-track permutations from the 6-track fixture.
        let stations = PencilRoute.resampleStrokeByArcLength(stroke, count: 3)
        var bestOracleCost = Double.infinity
        var bestOracleOrder: [UUID] = []
        for i in 0..<map.rows.count {
            let d0 = hypot(map.positions[i].x - stations[0].x, map.positions[i].y - stations[0].y)
            guard d0 <= corridor else { continue }
            let c0 = PencilRoute.openingStopCost(distance: d0, corridorRadius: corridor)
            for j in 0..<map.rows.count where j != i {
                let d1 = hypot(map.positions[j].x - stations[1].x, map.positions[j].y - stations[1].y)
                guard d1 <= corridor else { continue }
                let c1 = PencilRoute.stepCost(from: map.rows[i], to: map.rows[j], toDistance: d1, corridorRadius: corridor).cost
                for k in 0..<map.rows.count where k != i && k != j {
                    let d2 = hypot(map.positions[k].x - stations[2].x, map.positions[k].y - stations[2].y)
                    guard d2 <= corridor else { continue }
                    let c2 = PencilRoute.stepCost(from: map.rows[j], to: map.rows[k], toDistance: d2, corridorRadius: corridor).cost
                    let total = c0 + c1 + c2
                    let rTotal = Int64((total * 1_000_000.0).rounded(.toNearestOrEven))
                    let rBest = bestOracleCost.isFinite ? Int64((bestOracleCost * 1_000_000.0).rounded(.toNearestOrEven)) : Int64.max
                    if rTotal < rBest {
                        bestOracleCost = total
                        bestOracleOrder = [map.rows[i].trackID, map.rows[j].trackID, map.rows[k].trackID]
                    }
                }
            }
        }
        XCTAssertEqual(solution.draft.orderedIDs, bestOracleOrder)
        XCTAssertEqual(solution.totalCost, bestOracleCost, accuracy: 1e-6)
    }

    func testPencilRouteSparseSelfCrossingHolesAndInvalidPins() throws {
        let idStart = deterministicUUID(10)
        let idEndNearStart = deterministicUUID(11)
        let idUnavailable = deterministicUUID(12)
        let vec = makeVector(timbreBase: 0.3, brightness: 0.4, energy: 0.4)

        let map = buildSyntheticSoundMap(positions: [
            (idStart, SIMD2<Float>(0.15, 0.50), vec, HarmonicTrackProfile(trackID: idStart, key: nil, bpm: nil), "a", true),
            (idEndNearStart, SIMD2<Float>(0.16, 0.51), vec, HarmonicTrackProfile(trackID: idEndNearStart, key: nil, bpm: nil), "b", true),
            (idUnavailable, SIMD2<Float>(0.50, 0.50), vec, HarmonicTrackProfile(trackID: idUnavailable, key: nil, bpm: nil), "c", false)
        ])

        // U-shaped stroke starts near (0.15, 0.50), detours through an empty desert at (0.85, 0.50), returns to (0.16, 0.51).
        let uStroke = [
            SIMD2<Float>(0.15, 0.50),
            SIMD2<Float>(0.85, 0.50),
            SIMD2<Float>(0.16, 0.51)
        ]
        let solution = try PencilRoute.solve(
            stroke: uStroke,
            stops: 5,
            pins: [0: idStart, 4: idEndNearStart],
            in: map,
            corridorRadius: 0.08
        )
        XCTAssertEqual(solution.draft.orderedIDs.first, idStart)
        XCTAssertEqual(solution.draft.orderedIDs.last, idEndNearStart)
        XCTAssertEqual(Set(solution.draft.orderedIDs).count, solution.draft.orderedIDs.count, "Self-crossing return must never repeat a track ID")
        XCTAssertFalse(solution.holeIndices.isEmpty, "Empty middle corridor must surface explicit holes instead of hidden detours")
        XCTAssertTrue(solution.stops.contains(where: { $0.isHole && $0.trackID == nil }))

        // Invalid pins & input validation.
        XCTAssertThrowsError(try PencilRoute.solve(stroke: [], stops: 4, pins: [:], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .emptyStroke)
        }
        XCTAssertThrowsError(try PencilRoute.solve(stroke: uStroke, stops: 1, pins: [:], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .invalidStopCount(1))
        }
        XCTAssertThrowsError(try PencilRoute.solve(stroke: uStroke, stops: 4, pins: [4: idStart], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .invalidPinIndex(4))
        }
        XCTAssertThrowsError(try PencilRoute.solve(stroke: uStroke, stops: 4, pins: [0: deterministicUUID(999)], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .unknownPinnedTrack(deterministicUUID(999)))
        }
        XCTAssertThrowsError(try PencilRoute.solve(stroke: uStroke, stops: 4, pins: [0: idStart, 3: idStart], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .duplicatePinnedTrack(idStart))
        }
        XCTAssertThrowsError(try PencilRoute.solve(stroke: uStroke, stops: 4, pins: [1: idUnavailable], in: map)) {
            XCTAssertEqual($0 as? PencilRouteError, .unavailablePinnedTrack(idUnavailable))
        }
    }

    // MARK: - 4. Session Lines Counterexample, Homonyms, Compilations, Paging & Transit Layout

    func testSessionLinesRequiredCounterexampleCompilationsHomonymsAndTransitLayout() async throws {
        let db = try LibraryDatabase(inMemory: true)

        let trackA1 = Track(
            id: deterministicUUID(201),
            filePath: "/music/releaseA/01.flac",
            format: .flac,
            title: "Dawn",
            artists: ["Nila"],
            album: "Release A",
            albumArtists: ["Nila"],
            trackNumber: 1,
            discNumber: 1,
            year: 1974,
            catalogNumber: "BN 81001",
            recordLabel: "Blue Note",
            performers: ["Ren"],
            musicBrainzReleaseID: "rel-A"
        )
        let trackA2 = Track(
            id: deterministicUUID(202),
            filePath: "/music/releaseA/02.flac",
            format: .flac,
            title: "Dusk",
            artists: ["Vale"],
            album: "Release A",
            albumArtists: ["Nila"],
            trackNumber: 2,
            discNumber: 1,
            year: 1974,
            catalogNumber: "BN 81001",
            recordLabel: "Blue Note",
            musicBrainzReleaseID: "rel-A"
        )
        let trackB1 = Track(
            id: deterministicUUID(203),
            filePath: "/music/releaseB/01.flac",
            format: .flac,
            title: "Night",
            artists: ["Ren"],
            album: "Release B",
            albumArtists: ["Ren"],
            trackNumber: 1,
            discNumber: 1,
            year: 1971, // Intentionally earlier than Release A to test backward-in-time directed routes!
            customFields: ["RECORDINGENGINEER": ["Sol"]],
            musicBrainzReleaseID: "rel-B"
        )
        // Unrelated homonym "Vale" on unrelated edition C with distinct single-artist MBID.
        let trackC1 = Track(
            id: deterministicUUID(204),
            filePath: "/music/releaseC/01.flac",
            format: .flac,
            title: "Solo Piece",
            artists: ["Vale"],
            album: "Unrelated C",
            albumArtists: ["Vale"],
            trackNumber: 1,
            discNumber: 1,
            year: 1995,
            musicBrainzReleaseID: "rel-C",
            musicBrainzArtistID: "mb-artist-vale-other"
        )
        // Compilation tracks: MUST NEVER create a same-edition collaboration between Maren and Taro!
        let comp1 = Track(
            id: deterministicUUID(205),
            filePath: "/music/comp/01.flac",
            format: .flac,
            title: "Comp Track 1",
            artists: ["Maren"],
            album: "Autumn Sampler",
            albumArtists: ["Various Artists"],
            trackNumber: 1,
            discNumber: 1,
            year: 1982,
            isCompilation: true,
            musicBrainzReleaseID: "rel-comp"
        )
        let comp2 = Track(
            id: deterministicUUID(206),
            filePath: "/music/comp/02.flac",
            format: .flac,
            title: "Comp Track 2",
            artists: ["Taro"],
            album: "Autumn Sampler",
            albumArtists: ["Various Artists"],
            trackNumber: 2,
            discNumber: 1,
            year: 1982,
            isCompilation: true,
            musicBrainzReleaseID: "rel-comp"
        )

        try await db.upsertTracks([trackA1, trackA2, trackB1, trackC1, comp1, comp2])
        let indexed = try await db.refreshCreditIndex(limit: 100)
        XCTAssertEqual(indexed, 6)

        // Verify SQLite uses our credit index on lookup.
        let planLines = try await db.explainCreditQueryPlan(for: CreditID(kind: .contributor, displayName: "Ren"))
        XCTAssertTrue(planLines.joined(separator: "\n").contains("idx_credit_occurrence_unique"))

        // Typed IDs never equate same-name contributor vs label.
        let labelBlueNote = CreditID(kind: .label, displayName: "Blue Note")
        let contribBlueNote = CreditID(kind: .contributor, displayName: "Blue Note")
        XCTAssertNotEqual(labelBlueNote, contribBlueNote)

        let search = SessionLineSearch(database: db)
        let nila = CreditID(kind: .contributor, displayName: "Nila")
        let ren = CreditID(kind: .contributor, displayName: "Ren")
        let sol = CreditID(kind: .contributor, displayName: "Sol")
        let vale = CreditID(kind: .contributor, displayName: "Vale")

        // Required counterexample 1: Nila -> Sol returns A1 then B1 with Ren as transfer.
        let nilaToSol = try await search.trace(ThreadQuery(start: nila, target: sol, allowedRelations: .strict))
        XCTAssertTrue(nilaToSol.isConnected)
        XCTAssertEqual(nilaToSol.transfers.count, 2)
        XCTAssertEqual(nilaToSol.transfers[0].toEntity, ren)
        XCTAssertEqual(nilaToSol.transfers[0].kind, .sameTrack)
        XCTAssertEqual(nilaToSol.transfers[1].toEntity, sol)
        XCTAssertEqual(nilaToSol.transfers[1].toOccurrence.role, .engineer)
        XCTAssertEqual(nilaToSol.orderedWitnessTrackIDs, [trackA1.id, trackB1.id])

        // Required counterexample 2: Nila -> Vale is unreachable in strict mode (even though Nila is albumArtist on A2!).
        let nilaToValeStrict = try await search.trace(ThreadQuery(start: nila, target: vale, allowedRelations: .strict))
        XCTAssertFalse(nilaToValeStrict.isConnected)
        XCTAssertTrue(nilaToValeStrict.transfers.isEmpty)

        // Required counterexample 3: With confirmed edition A and `.sameEdition` enabled, Nila -> Vale is a split stop [A1, A2].
        let nilaToValeSplit = try await search.trace(ThreadQuery(start: nila, target: vale, allowedRelations: .standard))
        XCTAssertTrue(nilaToValeSplit.isConnected)
        XCTAssertEqual(nilaToValeSplit.transfers.count, 1)
        XCTAssertEqual(nilaToValeSplit.transfers[0].kind, .sameEditionSplit)
        XCTAssertEqual(nilaToValeSplit.orderedWitnessTrackIDs, [trackA1.id, trackA2.id])

        // Required counterexample 4: Compilation NEVER creates a false collaboration even with `.sameEdition`.
        let maren = CreditID(kind: .contributor, displayName: "Maren")
        let taro = CreditID(kind: .contributor, displayName: "Taro")
        let falseComp = try await search.trace(ThreadQuery(start: maren, target: taro, allowedRelations: .standard))
        XCTAssertFalse(falseComp.isConnected, "Compilation must never accidentally create a collaboration")

        // Local per-occurrence split separates homonyms without writing tags.
        let a2OccKey = try XCTUnwrap(nilaToValeSplit.transfers.first?.toOccurrence.occurrenceKey)
        let disambiguated = try await search.trace(
            ThreadQuery(start: nila, target: vale, allowedRelations: .standard, disambiguatedSplits: [a2OccKey])
        )
        XCTAssertFalse(disambiguated.isConnected, "Unrelated Vale on edition C must never link once A2 occurrence is split")

        // TransitLayout: monotonic year columns (1971 before 1974), backward-in-time directed route 1 -> 2,
        // pinned focus lane, compact 2-lane truncation with offscreen continuations.
        let fullPlan = TransitLayout.arrange(nilaToSol, laneLimit: 4, captionWidths: [trackA1.id: 110, trackB1.id: 240])
        XCTAssertEqual(fullPlan.lanes.first?.isFocusLane, true)
        XCTAssertEqual(fullPlan.lanes.first?.entity, nila)
        XCTAssertEqual(fullPlan.columns.compactMap(\.releaseYear), [1971, 1974])
        XCTAssertEqual(fullPlan.stops.map(\.routeOrderNumber), [1, 2])
        XCTAssertTrue(fullPlan.segments.contains(where: { $0.isBackwardInTime }), "1974 -> 1971 route must preserve backward traversal")
        XCTAssertTrue(fullPlan.stops.first(where: { $0.trackID == trackB1.id })?.captionInMargin == true)

        let compactPlan = TransitLayout.arrange(nilaToSol, laneLimit: 2)
        XCTAssertLessThanOrEqual(compactPlan.lanes.count, 2)
        XCTAssertFalse(compactPlan.offscreenContinuationEntities.isEmpty)
    }

    // MARK: - 5. Rehearsal Math: Tape/Lock Ratios, Reference Validation, Integer Ramps & Wheel Coast

    func testRehearsalMathRatiosValidationIntegerRampAndWheelCoast() throws {
        // Exact unity passthrough.
        let unity = try RehearsalMath.ratios(for: .unity)
        XCTAssertTrue(unity.isUnity)
        XCTAssertEqual(unity.coupledResampleRatio, 1.0, accuracy: 1e-12)
        XCTAssertEqual(unity.stretchRatio, 1.0, accuracy: 1e-12)
        XCTAssertEqual(unity.appliedPitchCents, 0.0, accuracy: 1e-12)

        // Tape mode: +12% ≈ +196.2¢, -12% ≈ -221.3¢, semitone asymmetry 2^(n/12).
        let tapeUp = try RehearsalMath.ratios(for: PracticeDrive(mode: .tape, rate: 1.12))
        XCTAssertEqual(tapeUp.appliedPitchCents, 196.1977, accuracy: 0.05)
        XCTAssertEqual(tapeUp.stretchRatio, 1.0, accuracy: 1e-12)
        XCTAssertFalse(tapeUp.isUnity)

        let tapeDown = try RehearsalMath.ratios(for: PracticeDrive(mode: .tape, rate: 0.88))
        XCTAssertEqual(tapeDown.appliedPitchCents, -221.3095, accuracy: 0.05)

        XCTAssertEqual(RehearsalMath.semitoneRate(semitones: 1), pow(2.0, 1.0 / 12.0), accuracy: 1e-12)
        XCTAssertNotEqual(
            RehearsalMath.semitoneRate(semitones: 1) - 1.0,
            1.0 - RehearsalMath.semitoneRate(semitones: -1),
            "Semitone notches must be exact 2^(n/12), never symmetric approximations"
        )

        // Lock mode: A440 -> 432 Hz (-31.77¢), A438 -> 432 Hz (-23.88¢).
        let lock440to432 = try RehearsalMath.ratios(for: PracticeDrive(
            mode: .lock,
            rate: 0.75,
            sourceReference: .assumeA440,
            targetReferenceHz: 432.0,
            fineTrimCents: 0.0
        ))
        XCTAssertEqual(lock440to432.coupledResampleRatio, 432.0 / 440.0, accuracy: 1e-9)
        XCTAssertEqual(lock440to432.appliedPitchCents, -31.76665, accuracy: 0.01)
        XCTAssertEqual(lock440to432.coupledResampleRatio * lock440to432.stretchRatio, 0.75, accuracy: 1e-12)

        let lock438to432 = try RehearsalMath.ratios(for: PracticeDrive(
            mode: .lock,
            rate: 1.0,
            sourceReference: .measured(hz: 438.0, provenance: "Wave L harmonic estimate"),
            targetReferenceHz: 432.0,
            fineTrimCents: 0.0
        ))
        XCTAssertEqual(lock438to432.appliedPitchCents, -23.8777, accuracy: 0.01)
        XCTAssertFalse(lock438to432.isUnity)

        // 1-cent fine trim at 1.0x MUST NOT snap to unity!
        let oneCent = try RehearsalMath.ratios(for: PracticeDrive(
            mode: .lock,
            rate: 1.0,
            sourceReference: .assumeA440,
            targetReferenceHz: nil,
            fineTrimCents: 1.0
        ))
        XCTAssertFalse(oneCent.isUnity, "A 1-cent correction must never snap to identity passthrough")
        XCTAssertEqual(oneCent.appliedPitchCents, 1.0, accuracy: 1e-9)

        // Invalid rate, invalid reference Hz, and unsupported stretch ratio.
        XCTAssertThrowsError(try RehearsalMath.ratios(for: PracticeDrive(mode: .lock, rate: 0.25))) {
            XCTAssertEqual($0 as? RehearsalMathError, .invalidRate(0.25))
        }
        XCTAssertThrowsError(try RehearsalMath.ratios(for: PracticeDrive(mode: .lock, rate: 1.0, sourceReference: .custom(hz: 0.0)))) {
            XCTAssertEqual($0 as? RehearsalMathError, .invalidReferenceHz(0.0))
        }
        XCTAssertThrowsError(try RehearsalMath.ratios(for: PracticeDrive(mode: .lock, rate: 1.0, sourceReference: .custom(hz: -440.0)))) {
            XCTAssertEqual($0 as? RehearsalMathError, .invalidReferenceHz(-440.0))
        }
        XCTAssertThrowsError(try RehearsalMath.ratios(for: PracticeDrive(mode: .lock, rate: 1.0, targetReferenceHz: 900.0))) {
            XCTAssertEqual($0 as? RehearsalMathError, .invalidReferenceHz(900.0))
        }
        XCTAssertThrowsError(try RehearsalMath.ratios(for: PracticeDrive(mode: .lock, rate: 0.5, fineTrimCents: 1_200.0))) { error in
            if case .unsupportedStretchRatio = (error as? RehearsalMathError) {
                // Expected
            } else {
                XCTFail("Expected unsupportedStretchRatio, got \(error)")
            }
        }

        // Integer basis-point training ramp: 7500 -> 10000 step 500, repeats 1 -> 6 steps, 6th pass (pass=5) hits 100%.
        let plan = TrainingPlan(startBasisPoints: 7_500, stepBasisPoints: 500, targetBasisPoints: 10_000, repeatsPerStep: 1)
        try RehearsalMath.validate(plan)
        XCTAssertEqual(RehearsalMath.totalSteps(for: plan), 6)
        let expectedRates = [0.75, 0.80, 0.85, 0.90, 0.95, 1.00, 1.00]
        for (pass, expected) in expectedRates.enumerated() {
            XCTAssertEqual(RehearsalMath.rate(pass: pass, plan: plan), expected, accuracy: 1e-12)
        }

        // Descending plan & invalid plan validation.
        let descPlan = TrainingPlan(startBasisPoints: 10_000, stepBasisPoints: 500, targetBasisPoints: 8_500, repeatsPerStep: 2)
        XCTAssertEqual(RehearsalMath.rate(pass: 0, plan: descPlan), 1.00, accuracy: 1e-12)
        XCTAssertEqual(RehearsalMath.rate(pass: 1, plan: descPlan), 1.00, accuracy: 1e-12)
        XCTAssertEqual(RehearsalMath.rate(pass: 2, plan: descPlan), 0.95, accuracy: 1e-12)
        XCTAssertEqual(RehearsalMath.rate(pass: 10, plan: descPlan), 0.85, accuracy: 1e-12)

        let badPlan = TrainingPlan(startBasisPoints: 7_500, stepBasisPoints: 0, targetBasisPoints: 10_000, repeatsPerStep: 1)
        XCTAssertThrowsError(try RehearsalMath.validate(badPlan)) {
            XCTAssertEqual($0 as? RehearsalMathError, .invalidTrainingPlan)
        }

        // Wheel coast integral: exact formula, 350 ms clamp, and 2 s travel cap.
        let exact = 4.0 * 0.13 * (1.0 - exp(-0.20 / 0.13))
        XCTAssertEqual(RehearsalMath.integrateWheelCoast(initialVelocity: 4.0, elapsedSeconds: 0.20, maxTravelSeconds: 2.0), exact, accuracy: 1e-9)
        let at350 = RehearsalMath.integrateWheelCoast(initialVelocity: 4.0, elapsedSeconds: 0.35, maxTravelSeconds: 2.0)
        let at900 = RehearsalMath.integrateWheelCoast(initialVelocity: 4.0, elapsedSeconds: 0.90, maxTravelSeconds: 2.0)
        XCTAssertEqual(at350, at900, accuracy: 1e-12, "Coast integration must clamp at 350 ms")
        XCTAssertEqual(RehearsalMath.integrateWheelCoast(initialVelocity: 100.0, elapsedSeconds: 0.35, maxTravelSeconds: 2.0), 2.0, accuracy: 1e-12)
        XCTAssertEqual(RehearsalMath.integrateWheelCoast(initialVelocity: -100.0, elapsedSeconds: 0.35, maxTravelSeconds: 2.0), -2.0, accuracy: 1e-12)
    }

    // MARK: - 6. Gatefold Layout & Bench Geometry

    func testGatefoldLayoutRigidHingeBackfaceHandoffAndVelocityLookahead() {
        let closed = GatefoldLayout.project(openFraction: 0.0, leafWidth: 320.0)
        XCTAssertEqual(closed.hingeAngleRadians, Double.pi, accuracy: 1e-9)
        XCTAssertTrue(closed.frontFaceVisible)
        XCTAssertFalse(closed.insideFaceVisible)
        XCTAssertEqual(closed.projectedLeafWidth, 320.0, accuracy: 1e-9)
        XCTAssertEqual(closed.contactShadowOpacity, 0.0, accuracy: 1e-9)
        XCTAssertEqual(closed.state, .closed)

        let edgeOn = GatefoldLayout.project(openFraction: 0.5, leafWidth: 320.0)
        XCTAssertEqual(edgeOn.hingeAngleRadians, Double.pi * 0.5, accuracy: 1e-9)
        XCTAssertFalse(edgeOn.frontFaceVisible)
        XCTAssertTrue(edgeOn.insideFaceVisible)
        XCTAssertEqual(edgeOn.projectedLeafWidth, 0.0, accuracy: 1e-6)
        XCTAssertEqual(edgeOn.contactShadowOpacity, 1.0, accuracy: 1e-9)

        let open = GatefoldLayout.project(openFraction: 1.0, leafWidth: 320.0)
        XCTAssertEqual(open.hingeAngleRadians, 0.0, accuracy: 1e-9)
        XCTAssertFalse(open.frontFaceVisible)
        XCTAssertTrue(open.insideFaceVisible)
        XCTAssertEqual(open.projectedLeafWidth, 320.0, accuracy: 1e-9)
        XCTAssertEqual(open.contactShadowOpacity, 0.0, accuracy: 1e-9)
        XCTAssertEqual(open.state, .open)

        // 100 ms lookahead release against 0.5 threshold.
        XCTAssertTrue(GatefoldLayout.shouldSettleOpen(openFraction: 0.42, velocityFractionPerSecond: 1.0))
        XCTAssertFalse(GatefoldLayout.shouldSettleOpen(openFraction: 0.42, velocityFractionPerSecond: 0.2))
        XCTAssertFalse(GatefoldLayout.shouldSettleOpen(openFraction: 0.58, velocityFractionPerSecond: -1.5))
    }

    func testBenchGeometryDecimationLogFrequencyObliqueRidgesAndFrameMapping() throws {
        // Min/max decimation must preserve a single-sample impulse peak inside a bucket.
        var samples = [Float](repeating: 0.0, count: 400)
        samples[157] = 0.95
        samples[158] = -0.82
        let decimated = BenchGeometry.decimateMinMax(samples: samples, pixelWidth: 40)
        XCTAssertEqual(decimated.count, 40)
        XCTAssertEqual(decimated[15].max, 0.95, accuracy: 1e-6)
        XCTAssertEqual(decimated[15].min, -0.82, accuracy: 1e-6)

        // Log frequency ruler round-trip (20 Hz -> 0, 20 kHz -> width, geometric midpoint 632.4555 Hz -> width/2).
        let width = 600.0
        XCTAssertEqual(BenchGeometry.logFrequencyX(hz: 20.0, minHz: 20.0, maxHz: 20_000.0, width: width), 0.0, accuracy: 1e-6)
        XCTAssertEqual(BenchGeometry.logFrequencyX(hz: 20_000.0, minHz: 20.0, maxHz: 20_000.0, width: width), width, accuracy: 1e-6)
        let x1k = BenchGeometry.logFrequencyX(hz: 1_000.0, minHz: 20.0, maxHz: 20_000.0, width: width)
        XCTAssertEqual(BenchGeometry.frequencyHz(forX: x1k, minHz: 20.0, maxHz: 20_000.0, width: width), 1_000.0, accuracy: 1e-6)

        // Oblique ridge polygon: foremost row 0 sits lower (larger Y) than receding row 47; fill polygon closes down to baselineY.
        let ridgeDB: [Float] = [-80, -40, -10, -50, -90]
        let front = BenchGeometry.obliqueRidgePolygon(ridgeDB: ridgeDB, rowIndex: 0, totalRows: 48, plotSize: CGSize(width: 480, height: 240))
        let back = BenchGeometry.obliqueRidgePolygon(ridgeDB: ridgeDB, rowIndex: 47, totalRows: 48, plotSize: CGSize(width: 480, height: 240))
        XCTAssertGreaterThan(front.baselineY, back.baselineY)
        XCTAssertEqual(front.tracePoints.count, 5)
        XCTAssertEqual(front.fillPolygon.count, 7)
        XCTAssertEqual(Double(front.fillPolygon.last!.y), front.baselineY, accuracy: 1e-6)

        // Recommended FFT sizes per Section 3.II.
        XCTAssertEqual(BenchGeometry.recommendedFFTSize(sampleRate: 48_000, longMode: false), 4_096)
        XCTAssertEqual(BenchGeometry.recommendedFFTSize(sampleRate: 96_000, longMode: false), 8_192)
        XCTAssertEqual(BenchGeometry.recommendedFFTSize(sampleRate: 192_000, longMode: false), 16_384)
        XCTAssertEqual(BenchGeometry.recommendedFFTSize(sampleRate: 192_000, longMode: true), 32_768)

        // Compensated source-time mapping formula.
        let mapped = BenchGeometry.mapOutputFrameToMediaSeconds(
            outputFrame: 96_128,
            outputOrigin: 48_000,
            mediaOriginSeconds: 10.0,
            delayFrames: 128.0,
            effectiveMediaRate: 0.75,
            sampleRate: 48_000.0
        )
        XCTAssertEqual(try XCTUnwrap(mapped), 10.75, accuracy: 1e-9)
    }

    // MARK: - 7. Artwork Edge Ink Contrast Algorithm

    func testArtworkEdgeInkWhiteBlackSplitTransparentAndBusyCorner() {
        let lightPaper = WaveKReferencePalette.light.instrumentPaper // #F5F1E7
        let darkPaper = WaveKReferencePalette.dark.instrumentPaper   // #191B1B

        // 1. White sleeve on light paper needs rules on all 4 edges + dark overlay ink without backing.
        let whitePixels = makeRGBAImage(width: 48, height: 48) { _, _ in (255, 255, 255, 255) }
        let whiteOnLight = ArtworkEdgeInk.sample(
            rgbaPixels: whitePixels, width: 48, height: 48, canvasRGB: lightPaper, overlayCorner: .bottomTrailing
        )
        XCTAssertTrue(whiteOnLight.topNeedsRule)
        XCTAssertTrue(whiteOnLight.bottomNeedsRule)
        XCTAssertTrue(whiteOnLight.leadingNeedsRule)
        XCTAssertTrue(whiteOnLight.trailingNeedsRule)
        XCTAssertFalse(whiteOnLight.overlayInkIsLight)
        XCTAssertFalse(whiteOnLight.overlayNeedsBacking)
        XCTAssertEqual(whiteOnLight.averageLuminance, 1.0, accuracy: 1e-6)

        // Same white sleeve on dark paper needs NO edge rules.
        let whiteOnDark = ArtworkEdgeInk.sample(
            rgbaPixels: whitePixels, width: 48, height: 48, canvasRGB: darkPaper, overlayCorner: .bottomTrailing
        )
        XCTAssertFalse(whiteOnDark.anyEdgeNeedsRule)

        // 2. Black sleeve on dark paper needs rules on all 4 edges + light overlay ink without backing.
        let blackPixels = makeRGBAImage(width: 48, height: 48) { _, _ in (0, 0, 0, 255) }
        let blackOnDark = ArtworkEdgeInk.sample(
            rgbaPixels: blackPixels, width: 48, height: 48, canvasRGB: darkPaper, overlayCorner: .topTrailing
        )
        XCTAssertTrue(blackOnDark.topNeedsRule)
        XCTAssertTrue(blackOnDark.bottomNeedsRule)
        XCTAssertTrue(blackOnDark.leadingNeedsRule)
        XCTAssertTrue(blackOnDark.trailingNeedsRule)
        XCTAssertTrue(blackOnDark.overlayInkIsLight)
        XCTAssertFalse(blackOnDark.overlayNeedsBacking)

        // 3. Split image (white top half, black bottom half) on light paper: top needs rule, bottom does not!
        let splitPixels = makeRGBAImage(width: 48, height: 48) { _, y in
            y < 24 ? (245, 241, 231, 255) : (20, 20, 20, 255)
        }
        let splitOnLight = ArtworkEdgeInk.sample(
            rgbaPixels: splitPixels, width: 48, height: 48, canvasRGB: lightPaper, overlayCorner: .bottomTrailing
        )
        XCTAssertTrue(splitOnLight.topNeedsRule)
        XCTAssertFalse(splitOnLight.bottomNeedsRule)
        XCTAssertTrue(splitOnLight.overlayInkIsLight, "Bottom-trailing corner is dark so light ink wins")

        // 4. Fully transparent PNG composites over destination matte -> contrast 1.0 < 1.3 -> all four edges need rule!
        let transparentPixels = makeRGBAImage(width: 48, height: 48) { _, _ in (255, 0, 0, 0) }
        let transparentOnLight = ArtworkEdgeInk.sample(
            rgbaPixels: transparentPixels, width: 48, height: 48, canvasRGB: lightPaper, overlayCorner: .topLeading
        )
        XCTAssertTrue(transparentOnLight.topNeedsRule)
        XCTAssertTrue(transparentOnLight.bottomNeedsRule)
        XCTAssertTrue(transparentOnLight.leadingNeedsRule)
        XCTAssertTrue(transparentOnLight.trailingNeedsRule)

        // 5. High-contrast black/white checkerboard corner -> worst-case contrast is 1:1 for both inks -> requires opaque backing!
        let checkerPixels = makeRGBAImage(width: 48, height: 48) { x, y in
            ((x + y) % 2 == 0) ? (255, 255, 255, 255) : (0, 0, 0, 255)
        }
        let checkerResult = ArtworkEdgeInk.sample(
            rgbaPixels: checkerPixels, width: 48, height: 48, canvasRGB: lightPaper, overlayCorner: .bottomTrailing
        )
        XCTAssertTrue(checkerResult.overlayNeedsBacking, "Neither light nor dark ink can clear 3:1 across both black and white corner pixels")
        XCTAssertTrue(checkerResult.overlayTextNeedsBacking)
    }

    // MARK: - 8. SQLite Wave M Schema Repair, Keyset Paging, Dirty Tracking & Listening Flight Commit

    func testWaveMSideTablesSchemaRepairStablePagingAndDirtyExclusion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveMDB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("library.sqlite")

        let t1ID = deterministicUUID(301)
        let t2ID = deterministicUUID(302)
        let t3ID = deterministicUUID(303)
        let modTime = Date(timeIntervalSince1970: 1_760_000_000)

        do {
            let db = try LibraryDatabase(url: dbURL)
            let t1 = Track(
                id: t1ID, filePath: "/m/1.flac", fileSize: 1000, dateModified: modTime,
                format: .flac, dynamicRangeDR: 11, title: "One", artists: ["Kira"], album: "First", year: 2020, bpm: 118, musicalKey: "8A"
            )
            let t2 = Track(
                id: t2ID, filePath: "/m/2.flac", fileSize: 2000, dateModified: modTime,
                format: .flac, title: "Two", artists: ["Kira", "Devon"], album: "First", year: 2020
            )
            let t3 = Track(
                id: t3ID, filePath: "/m/3.flac", fileSize: 3000, dateModified: modTime,
                format: .flac, title: "Three", artists: ["Devon"], album: "Second", year: 2021
            )
            try await db.upsertTracks([t1, t2, t3])

            let vec1 = makeVector(timbreBase: 0.2, brightness: 0.3, energy: 0.4)
            let vec2 = makeVector(timbreBase: 0.4, brightness: 0.6, energy: 0.7)
            try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: t1ID, vector: vec1.toBytes(), bpm: 120, energy: 0.4, brightness: 0.3, analyzedAt: modTime))
            // Legacy stale sonic feature whose analyzedAt predates dateModified:
            try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: t2ID, vector: vec2.toBytes(), bpm: 120, energy: 0.7, brightness: 0.6, analyzedAt: modTime.addingTimeInterval(-600)))
            // Fresh map_measurement for t1:
            try await db.upsertMapMeasurement(MapMeasurementRecord(
                trackID: t1ID, fileSize: 1000, modificationTime: modTime.timeIntervalSince1970,
                centroidHz: 1_850.0, tiltDBPerOctave: -1.2, measuredDR: 13.4, fingerprintVersion: 1
            ))

            // Keyset pagination over mapRows(afterID:limit:).
            let page1 = try await db.mapRows(afterID: nil, limit: 2)
            XCTAssertEqual(page1.count, 2)
            let page2 = try await db.mapRows(afterID: page1.last?.trackID, limit: 2)
            XCTAssertEqual(page2.count, 1)
            let all = page1 + page2
            XCTAssertEqual(all.map(\.trackID), [t1ID, t2ID, t3ID])

            let r1 = try XCTUnwrap(all.first(where: { $0.trackID == t1ID }))
            let r2 = try XCTUnwrap(all.first(where: { $0.trackID == t2ID }))
            let r3 = try XCTUnwrap(all.first(where: { $0.trackID == t3ID }))
            XCTAssertEqual(r1.provenance, .measured)
            XCTAssertEqual(r1.dynamicRangeDR ?? 0, 13.4, accuracy: 1e-6)
            XCTAssertEqual(r1.harmonicProfile.bpm ?? 0, 118.0, accuracy: 1e-6)
            XCTAssertEqual(r1.harmonicProfile.key, HarmonicKey.parse("8A"))
            XCTAssertEqual(r2.provenance, .stale, "Legacy sonic_features predating dateModified must be stale")
            XCTAssertNil(r2.harmonicProfile.bpm, "Never infer BPM certainty from sonic_features.bpm")
            XCTAssertEqual(r3.provenance, .unmapped)

            // Credit indexing, keyset pagination, dirty exclusion, and deletion cleanup.
            _ = try await db.refreshCreditIndex(limit: 10)
            let kira = CreditID(kind: .contributor, displayName: "Kira")
            let p1 = try await db.creditOccurrences(entity: kira, after: nil, limit: 1)
            XCTAssertEqual(p1.count, 1)
            let p2 = try await db.creditOccurrences(entity: kira, after: CreditCursor(after: p1[0]), limit: 10)
            XCTAssertEqual(p2.count, 1)
            XCTAssertNotEqual(p1[0].trackID, p2[0].trackID)

            // Marking t1 dirty hides it from lookup immediately until refreshed.
            try await db.markCreditDirty(trackIDs: [t1ID])
            let whileDirty = try await db.creditOccurrences(entity: kira, after: nil, limit: 10)
            XCTAssertEqual(whileDirty.map(\.trackID), [t2ID])

            _ = try await db.refreshCreditIndex(limit: 10)
            let afterRefresh = try await db.creditOccurrences(entity: kira, after: nil, limit: 10)
            XCTAssertEqual(afterRefresh.count, 2)
        }

        // Simulate a pre-Wave-M v7 database by dropping Wave M tables while keeping schema_version = 7.
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let dropSQL = """
            DROP TABLE IF EXISTS map_measurements;
            DROP TABLE IF EXISTS credit_occurrence;
            DROP TABLE IF EXISTS credit_dirty;
            DROP TABLE IF EXISTS listening_flight_receipts;
        """
        XCTAssertEqual(sqlite3_exec(rawDB, dropSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        // Reopen via v7 fast path: tables, indexes, and cursor repair must recreate idempotently!
        let reopened = try LibraryDatabase(url: dbURL)
        let repairedRows = try await reopened.mapRows(afterID: nil, limit: 10)
        XCTAssertEqual(repairedRows.count, 3)
        let repairedCount = try await reopened.refreshCreditIndex(limit: 10)
        XCTAssertEqual(repairedCount, 3, "Dropping credit_occurrence must reset backfill cursor so index rebuilds cleanly")
        let reopenedReceipt = try await reopened.fetchFlightReceipt(packID: "flight-v1")
        XCTAssertNil(reopenedReceipt)
    }

    func testListeningFlightCommitIdempotencyRepairUserFileLinkingAndRollback() async throws {
        let db = try LibraryDatabase(inMemory: true)

        let source = LibrarySource(id: deterministicUUID(400), name: "Sample Flight", rootPath: "/app/DemoLibrary/Flight-v1")
        let tA = Track(
            id: deterministicUUID(401),
            filePath: "/app/DemoLibrary/Flight-v1/qh_01.wav",
            format: .wav,
            durationSeconds: 6.0,
            dynamicRangeDR: 12,
            artworkHash: "art-qh",
            title: "Morning Light",
            artists: ["Quiet Harbor"],
            album: "Quiet Harbor",
            year: 2026
        )
        let tB = Track(
            id: deterministicUUID(402),
            filePath: "/app/DemoLibrary/Flight-v1/qh_rm_01.wav",
            format: .wav,
            durationSeconds: 6.0,
            dynamicRangeDR: 7,
            artworkHash: "art-qh-rm",
            title: "Morning Light (2026 Remaster)",
            artists: ["Quiet Harbor"],
            album: "Quiet Harbor (Remaster)",
            year: 2026
        )

        // Pre-install an identical user-owned file at `tB.filePath` with custom rating/title that must be preserved!
        var userExisting = Track(
            id: deterministicUUID(499),
            filePath: tB.filePath,
            format: .wav,
            durationSeconds: 6.0,
            title: "User Custom Title",
            artists: ["Quiet Harbor"],
            album: "User Shelf",
            rating: 100,
            contentSHA256: "sha256-b"
        )
        userExisting.isLoved = true
        try await db.upsertTrack(userExisting)

        let prepared = PreparedFlightImport(
            packID: "listening-flight-v1",
            packRevision: 1,
            source: source,
            tracks: [tA, tB],
            artworkRecords: [
                CachedArtwork(hash: "art-qh", mimeType: "image/png", width: 48, height: 48, data: Data([0x89, 0x50, 0x4E, 0x47]))
            ],
            entries: [
                FlightReceiptEntry(catalogueKey: "qh.01", trackID: tA.id, filePath: tA.filePath, contentDigest: "sha256-a", isOwnedCopy: true, artworkHash: "art-qh"),
                FlightReceiptEntry(catalogueKey: "qh.rm.01", trackID: tB.id, filePath: tB.filePath, contentDigest: "sha256-b", isOwnedCopy: true, artworkHash: "art-qh-rm")
            ]
        )

        // 1. First Keep commits tA as owned copy and links existing identical tB without taking deletion rights.
        let receipt1 = try await db.commitFlight(prepared)
        XCTAssertEqual(receipt1.entries.count, 2)
        let entryA = try XCTUnwrap(receipt1.entries.first(where: { $0.catalogueKey == "qh.01" }))
        let entryB = try XCTUnwrap(receipt1.entries.first(where: { $0.catalogueKey == "qh.rm.01" }))
        XCTAssertTrue(entryA.isOwnedCopy)
        XCTAssertFalse(entryB.isOwnedCopy, "Identical existing user file must link with isOwnedCopy = false")
        XCTAssertEqual(entryB.trackID, userExisting.id)

        let fetchedUserTrack = try await db.fetchTrack(id: userExisting.id)
        let preservedUserTrack = try XCTUnwrap(fetchedUserTrack)
        XCTAssertEqual(preservedUserTrack.title, "User Custom Title")
        XCTAssertEqual(preservedUserTrack.rating, 100)
        XCTAssertTrue(preservedUserTrack.isLoved)

        // Verify zero listening history seeded.
        let playEvents = try await db.fetchPlayEvents()
        XCTAssertTrue(playEvents.isEmpty)

        // 2. Second Keep is strictly idempotent (adds zero duplicate tracks).
        let receipt2 = try await db.commitFlight(prepared)
        XCTAssertEqual(receipt2.entries, receipt1.entries)
        let totalAfterSecondKeep = try await db.mapRows(afterID: nil, limit: 50).count
        XCTAssertEqual(totalAfterSecondKeep, 2)

        // 3. Delete one sample and re-run Keep -> repairs only the missing key!
        try await db.deleteTrack(id: tA.id)
        let countAfterDelete = try await db.mapRows(afterID: nil, limit: 50).count
        XCTAssertEqual(countAfterDelete, 1)
        let repaired = try await db.commitFlight(prepared)
        XCTAssertEqual(repaired.entries.count, 2)
        let countAfterRepair = try await db.mapRows(afterID: nil, limit: 50).count
        XCTAssertEqual(countAfterRepair, 2)

        // 4. Same-named file with DIFFERENT digest collides and rolls back cleanly without inserting anything.
        let collisionTrack = Track(
            id: deterministicUUID(501),
            filePath: tB.filePath,
            format: .wav,
            title: "Different Audio"
        )
        let collisionImport = PreparedFlightImport(
            packID: "listening-flight-collision",
            packRevision: 1,
            source: LibrarySource(id: deterministicUUID(500), name: "Collision", rootPath: "/app/DemoLibrary/Collision"),
            tracks: [collisionTrack],
            entries: [
                FlightReceiptEntry(catalogueKey: "col.01", trackID: collisionTrack.id, filePath: tB.filePath, contentDigest: "sha256-DIFFERENT")
            ]
        )
        do {
            _ = try await db.commitFlight(collisionImport)
            XCTFail("Expected filePathCollision error")
        } catch let error as ListeningFlightImportError {
            XCTAssertEqual(error, .filePathCollision(tB.filePath))
        }
        let noCollisionReceipt = try await db.fetchFlightReceipt(packID: "listening-flight-collision")
        XCTAssertNil(noCollisionReceipt)

        // 5. Remove Samples deletes owned tA while preserving linked user-owned tB!
        let removed = try await db.removeFlightReceipt(packID: "listening-flight-v1", deleteOwnedTracks: true)
        XCTAssertNotNil(removed)
        let goneReceipt = try await db.fetchFlightReceipt(packID: "listening-flight-v1")
        XCTAssertNil(goneReceipt)
        let goneA = try await db.fetchTrack(id: tA.id)
        XCTAssertNil(goneA)
        let survivingUserB = try await db.fetchTrack(id: userExisting.id)
        XCTAssertNotNil(survivingUserB, "Removing sample flight must never delete linked user-owned files")
    }
}
