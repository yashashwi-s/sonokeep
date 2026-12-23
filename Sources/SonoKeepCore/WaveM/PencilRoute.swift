import Foundation

// MARK: - Wave M Scene I ("Sound Map") Pencil Route Solver

/// Per-transition acoustic, harmonic, and cost explanation between two consecutive resolved stops.
public struct RouteTransitionDetail: Codable, Sendable, Equatable, Hashable {
    public let fromTrackID: UUID
    public let toTrackID: UUID
    public let cosineSimilarity: Double
    public let harmonicTransition: HarmonicTransition
    /// `true` when neither key nor tempo compatibility was known (neutral 0.5 transition score).
    public let isCompatibilityUnknown: Bool
    public let stepCost: Double

    public init(
        fromTrackID: UUID,
        toTrackID: UUID,
        cosineSimilarity: Double,
        harmonicTransition: HarmonicTransition,
        isCompatibilityUnknown: Bool,
        stepCost: Double
    ) {
        self.fromTrackID = fromTrackID
        self.toTrackID = toTrackID
        self.cosineSimilarity = cosineSimilarity
        self.harmonicTransition = harmonicTransition
        self.isCompatibilityUnknown = isCompatibilityUnknown
        self.stepCost = stepCost
    }
}

/// Per-station outcome along a resampled pencil stroke (either a resolved stop or an explicit open hole).
public struct PathStopDetail: Codable, Sendable, Equatable, Hashable {
    public let stationIndex: Int
    public let stationPoint: SIMD2<Float>
    public let trackID: UUID?
    public let snappedPoint: SIMD2<Float>?
    public let snapDistance: Float?
    public let isPinned: Bool
    public let isHole: Bool
    /// Coincident or nearby eligible alternatives in deterministic UUID/distance order for cycling.
    public let alternateCandidateIDs: [UUID]

    public init(
        stationIndex: Int,
        stationPoint: SIMD2<Float>,
        trackID: UUID?,
        snappedPoint: SIMD2<Float>?,
        snapDistance: Float?,
        isPinned: Bool,
        isHole: Bool,
        alternateCandidateIDs: [UUID] = []
    ) {
        self.stationIndex = stationIndex
        self.stationPoint = stationPoint
        self.trackID = trackID
        self.snappedPoint = snappedPoint
        self.snapDistance = snapDistance
        self.isPinned = isPinned
        self.isHole = isHole
        self.alternateCandidateIDs = alternateCandidateIDs
    }
}

/// Complete route solution returned by `PencilRoute.solve(stroke:stops:pins:in:)`.
public struct PathSolution: Codable, Sendable, Equatable, Hashable {
    public let draft: RouteDraft
    public let stops: [PathStopDetail]
    /// Station indices where no eligible candidate existed within the corridor ("Widen Here").
    public let holeIndices: [Int]
    /// Snap distances aligned 1:1 with `stops` (`nil` at holes).
    public let snapDistances: [Float?]
    /// Transitions between consecutive resolved stops.
    public let transitions: [RouteTransitionDetail]
    public let totalCost: Double
    public let corridorRadius: Float
    /// Discloses approximate routing whenever beam pruning trimmed at least one partial path.
    public let isApproximate: Bool
    public let stationPoints: [SIMD2<Float>]

    public init(
        draft: RouteDraft,
        stops: [PathStopDetail],
        holeIndices: [Int],
        snapDistances: [Float?],
        transitions: [RouteTransitionDetail],
        totalCost: Double,
        corridorRadius: Float,
        isApproximate: Bool,
        stationPoints: [SIMD2<Float>]
    ) {
        self.draft = draft
        self.stops = stops
        self.holeIndices = holeIndices
        self.snapDistances = snapDistances
        self.transitions = transitions
        self.totalCost = totalCost
        self.corridorRadius = corridorRadius
        self.isApproximate = isApproximate
        self.stationPoints = stationPoints
    }
}

/// Typed validation errors for `PencilRoute.solve`.
public enum PencilRouteError: Error, LocalizedError, Sendable, Equatable {
    case emptyStroke
    case invalidStopCount(Int)
    case invalidPinIndex(Int)
    case unknownPinnedTrack(UUID)
    case duplicatePinnedTrack(UUID)
    case unavailablePinnedTrack(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyStroke:
            return String(localized: "Cannot solve a route from an empty pencil stroke.")
        case .invalidStopCount(let count):
            return String(localized: "Stop count \(count) is outside the supported range \(PencilRoute.minStops)...\(PencilRoute.maxStops).")
        case .invalidPinIndex(let idx):
            return String(localized: "Pinned station index \(idx) is out of range.")
        case .unknownPinnedTrack(let id):
            return String(localized: "Pinned track \(id.uuidString) is not present in the Sound Map.")
        case .duplicatePinnedTrack(let id):
            return String(localized: "Track \(id.uuidString) cannot be pinned at more than one station.")
        case .unavailablePinnedTrack(let id):
            return String(localized: "Pinned track \(id.uuidString) is unavailable for playback.")
        }
    }
}

/// Deterministic beam-search route solver over a `SoundMap` (Section 3.I.7).
///
/// - Resamples stroke by arc length into `2...50` stations (default `12`), preserving turn order across self-intersections.
/// - Expands packed spatial-index rings up to `16` nearest eligible candidates within `0.08 * sqrt(2)` corridor.
/// - Beam width `12`, visited-ID set per path, separate fixed pin set.
/// - Cost: `0.52 * min(1, (d / corridor)^2) + 0.23 * (1 - cosine) / 2 + 0.20 * (1 - transition.score) + 0.05 * sameRecentArtist`.
/// - First stop uses geometry only. Ties break by rounded cost (`1e-6`), then UUID byte order.
public enum PencilRoute: Sendable {
    public static let minStops: Int = 2
    public static let maxStops: Int = 50
    public static let defaultStops: Int = 12
    public static let beamWidth: Int = 12
    public static let maxCandidatesPerStation: Int = 16
    /// Visible `0.08`-field-diagonal corridor in unit `[0, 1]²` space (`0.08 * sqrt(2)`).
    public static let defaultCorridorRadius: Float = Float(0.08 * 2.0.squareRoot())

    public static let geometryWeight: Double = 0.52
    public static let timbreWeight: Double = 0.23
    public static let harmonicWeight: Double = 0.20
    public static let sameArtistWeight: Double = 0.05

    /// Geometry-only cost for the opening stop (`0.52 * min(1, (d / corridor)^2)`).
    public static func openingStopCost(distance: Float, corridorRadius: Float) -> Double {
        let safeCorridor = max(1e-6, Double(corridorRadius))
        let ratio = Double(max(0.0, distance)) / safeCorridor
        return geometryWeight * min(1.0, ratio * ratio)
    }

    /// Exact step cost from `fromRow` to `toRow` at `toDistance` within `corridorRadius`.
    public static func stepCost(
        from fromRow: MapRow,
        to toRow: MapRow,
        toDistance: Float,
        corridorRadius: Float
    ) -> (cost: Double, cosine: Double, transition: HarmonicTransition) {
        let geom = openingStopCost(distance: toDistance, corridorRadius: corridorRadius)
        let cosine: Double
        if let v1 = fromRow.vector, let v2 = toRow.vector {
            cosine = Double(v1.cosineSimilarity(to: v2))
        } else {
            cosine = 0.0
        }
        let timbre = timbreWeight * (1.0 - max(-1.0, min(1.0, cosine))) * 0.5
        let transition = HarmonicFlowPlanner.transition(from: fromRow.harmonicProfile, to: toRow.harmonicProfile)
        let harmonic = harmonicWeight * (1.0 - max(0.0, min(1.0, transition.score)))
        let sameArtist = (!fromRow.artistKey.isEmpty && fromRow.artistKey == toRow.artistKey) ? 1.0 : 0.0
        let artistPenalty = sameArtistWeight * sameArtist
        return (geom + timbre + harmonic + artistPenalty, cosine, transition)
    }

    /// Solves the best route along `stroke` for `stops` stations honoring fixed `pins`.
    public static func solve(
        stroke: [SIMD2<Float>],
        stops: Int = defaultStops,
        pins: [Int: UUID] = [:],
        in map: SoundMap,
        corridorRadius: Float = defaultCorridorRadius,
        generation: UInt64 = 0,
        deduplicateRecordings: Bool = true
    ) throws -> PathSolution {
        let finiteStroke = stroke.filter { $0.x.isFinite && $0.y.isFinite }
        guard !finiteStroke.isEmpty else {
            throw PencilRouteError.emptyStroke
        }
        guard (minStops...maxStops).contains(stops) else {
            throw PencilRouteError.invalidStopCount(stops)
        }

        let safeCorridor = (corridorRadius.isFinite && corridorRadius > 0.0) ? corridorRadius : defaultCorridorRadius

        // Validate pins against bounds, map membership, duplicates, and availability.
        var pinnedRowByStation: [Int: Int] = [:]
        var pinnedRowSet = Set<Int>()
        for (stationIdx, trackID) in pins.sorted(by: { $0.key < $1.key }) {
            guard (0..<stops).contains(stationIdx) else {
                throw PencilRouteError.invalidPinIndex(stationIdx)
            }
            guard let rowIdx = map.rowIndex(for: trackID) else {
                throw PencilRouteError.unknownPinnedTrack(trackID)
            }
            guard map.rows[rowIdx].isAvailable else {
                throw PencilRouteError.unavailablePinnedTrack(trackID)
            }
            guard pinnedRowSet.insert(rowIdx).inserted else {
                throw PencilRouteError.duplicatePinnedTrack(trackID)
            }
            pinnedRowByStation[stationIdx] = rowIdx
        }

        // Resample stroke uniformly by arc length (preserves exact traversal order across self-intersections).
        let stationPoints = resampleStrokeByArcLength(finiteStroke, count: stops)

        // Gather candidates per station using packed cell rings.
        struct StationCandidate {
            let rowIdx: Int
            let distance: Float
        }

        var stationCandidates: [[StationCandidate]] = []
        stationCandidates.reserveCapacity(stops)
        for s in 0..<stops {
            let pt = stationPoints[s]
            if let pinnedIdx = pinnedRowByStation[s] {
                let d = distance(map.positions[pinnedIdx], pt)
                stationCandidates.append([StationCandidate(rowIdx: pinnedIdx, distance: d)])
            } else {
                let found = gatherCandidates(
                    near: pt,
                    in: map,
                    corridorRadius: safeCorridor,
                    excludedRows: pinnedRowSet,
                    limit: maxCandidatesPerStation
                )
                stationCandidates.append(found.map { StationCandidate(rowIdx: $0.rowIdx, distance: $0.distance) })
            }
        }

        // Precompute pairwise transition edge costs (excluding destination geometry term) once per neighbor pair.
        struct PairKey: Hashable {
            let fromRow: Int
            let toRow: Int
        }
        struct PairMetrics {
            let pairCost: Double
            let cosine: Double
            let transition: HarmonicTransition
        }

        var pairCache: [PairKey: PairMetrics] = [:]

        func metrics(from fromIdx: Int, to toIdx: Int) -> PairMetrics {
            let key = PairKey(fromRow: fromIdx, toRow: toIdx)
            if let cached = pairCache[key] { return cached }
            let fromRow = map.rows[fromIdx]
            let toRow = map.rows[toIdx]
            let cosine: Double
            if let v1 = fromRow.vector, let v2 = toRow.vector {
                cosine = Double(v1.cosineSimilarity(to: v2))
            } else {
                cosine = 0.0
            }
            let timbre = timbreWeight * (1.0 - max(-1.0, min(1.0, cosine))) * 0.5
            let transition = HarmonicFlowPlanner.transition(from: fromRow.harmonicProfile, to: toRow.harmonicProfile)
            let harmonic = harmonicWeight * (1.0 - max(0.0, min(1.0, transition.score)))
            let sameArtist = (!fromRow.artistKey.isEmpty && fromRow.artistKey == toRow.artistKey) ? 1.0 : 0.0
            let pairCost = timbre + harmonic + sameArtistWeight * sameArtist
            let computed = PairMetrics(pairCost: pairCost, cosine: cosine, transition: transition)
            pairCache[key] = computed
            return computed
        }

        // Beam search across stations 0..<stops.
        struct BeamState {
            /// Row index per station (`nil` if unresolved hole).
            var choices: [Int?]
            var visitedRows: Set<Int>
            var visitedRecordings: Set<String>
            var lastResolvedRow: Int?
            var totalCost: Double
            /// Compact list of resolved row indices for lexicographical UUID-order tie-breaking.
            var resolvedRowIndices: [Int]
        }

        var beam: [BeamState] = [
            BeamState(
                choices: [],
                visitedRows: [],
                visitedRecordings: [],
                lastResolvedRow: nil,
                totalCost: 0.0,
                resolvedRowIndices: []
            )
        ]
        var isApproximate = false

        for s in 0..<stops {
            let candidates = stationCandidates[s]
            let isPinned = pinnedRowByStation[s] != nil

            if candidates.isEmpty {
                for idx in 0..<beam.count {
                    beam[idx].choices.append(nil)
                }
                continue
            }

            // Pre-populate pairwise metrics for all (prevRow, candRow) transitions once before beam expansion.
            if s > 0 {
                var activePrevRows = Set<Int>()
                for state in beam {
                    if let prev = state.lastResolvedRow {
                        activePrevRows.insert(prev)
                    }
                }
                for prev in activePrevRows {
                    for cand in candidates where cand.rowIdx != prev {
                        _ = metrics(from: prev, to: cand.rowIdx)
                    }
                }
            }

            var nextBeam: [BeamState] = []
            nextBeam.reserveCapacity(beam.count * candidates.count)

            for state in beam {
                for cand in candidates {
                    if state.visitedRows.contains(cand.rowIdx) {
                        continue
                    }
                    let row = map.rows[cand.rowIdx]
                    // Deduplicate by explicit recording ID (never conflating CUE siblings by file hash).
                    let recKey: String? = (deduplicateRecordings && !isPinned) ? row.recordingID : nil
                    if let recKey, state.visitedRecordings.contains(recKey) {
                        continue
                    }

                    let geomCost = openingStopCost(distance: cand.distance, corridorRadius: safeCorridor)
                    let incrementalCost: Double
                    if let prevRow = state.lastResolvedRow {
                        incrementalCost = geomCost + metrics(from: prevRow, to: cand.rowIdx).pairCost
                    } else {
                        // First stop uses geometry only.
                        incrementalCost = geomCost
                    }

                    var newChoices = state.choices
                    newChoices.append(cand.rowIdx)
                    var newVisited = state.visitedRows
                    newVisited.insert(cand.rowIdx)
                    var newRecordings = state.visitedRecordings
                    if let recKey { newRecordings.insert(recKey) }
                    var newResolved = state.resolvedRowIndices
                    newResolved.append(cand.rowIdx)

                    nextBeam.append(
                        BeamState(
                            choices: newChoices,
                            visitedRows: newVisited,
                            visitedRecordings: newRecordings,
                            lastResolvedRow: cand.rowIdx,
                            totalCost: state.totalCost + incrementalCost,
                            resolvedRowIndices: newResolved
                        )
                    )
                }
            }

            if nextBeam.isEmpty {
                // Every nearby candidate was already visited on an earlier station: leave an open hole.
                for idx in 0..<beam.count {
                    beam[idx].choices.append(nil)
                }
                continue
            }

            // Deterministic tie-breaking: rounded cost to 10^-6, then UUID byte order (`rowIndex` order).
            nextBeam.sort { lhs, rhs in
                let costL = Int64((lhs.totalCost * 1_000_000.0).rounded(.toNearestOrEven))
                let costR = Int64((rhs.totalCost * 1_000_000.0).rounded(.toNearestOrEven))
                if costL != costR { return costL < costR }
                let minCount = min(lhs.resolvedRowIndices.count, rhs.resolvedRowIndices.count)
                for i in 0..<minCount {
                    if lhs.resolvedRowIndices[i] != rhs.resolvedRowIndices[i] {
                        return lhs.resolvedRowIndices[i] < rhs.resolvedRowIndices[i]
                    }
                }
                return lhs.resolvedRowIndices.count < rhs.resolvedRowIndices.count
            }

            if nextBeam.count > beamWidth {
                isApproximate = true
                beam = Array(nextBeam.prefix(beamWidth))
            } else {
                beam = nextBeam
            }
        }

        let best = beam[0]
        var stopDetails: [PathStopDetail] = []
        stopDetails.reserveCapacity(stops)
        var orderedIDs: [UUID] = []
        var draftPinnedIndices: [Int] = []
        var holeIndices: [Int] = []
        var snapDistances: [Float?] = []
        var resolvedSequence: [(stationIdx: Int, rowIdx: Int, snapDist: Float)] = []

        for s in 0..<stops {
            let pt = stationPoints[s]
            let isPinned = pinnedRowByStation[s] != nil
            if let chosenRow = best.choices[s] {
                let row = map.rows[chosenRow]
                let pos = map.positions[chosenRow]
                let dist = distance(pos, pt)
                let alternates = stationCandidates[s]
                    .filter { $0.rowIdx != chosenRow }
                    .map { map.rows[$0.rowIdx].trackID }
                if isPinned {
                    draftPinnedIndices.append(orderedIDs.count)
                }
                orderedIDs.append(row.trackID)
                snapDistances.append(dist)
                resolvedSequence.append((s, chosenRow, dist))
                stopDetails.append(
                    PathStopDetail(
                        stationIndex: s,
                        stationPoint: pt,
                        trackID: row.trackID,
                        snappedPoint: pos,
                        snapDistance: dist,
                        isPinned: isPinned,
                        isHole: false,
                        alternateCandidateIDs: alternates
                    )
                )
            } else {
                holeIndices.append(s)
                snapDistances.append(nil)
                stopDetails.append(
                    PathStopDetail(
                        stationIndex: s,
                        stationPoint: pt,
                        trackID: nil,
                        snappedPoint: nil,
                        snapDistance: nil,
                        isPinned: isPinned,
                        isHole: true,
                        alternateCandidateIDs: []
                    )
                )
            }
        }

        var transitions: [RouteTransitionDetail] = []
        if resolvedSequence.count >= 2 {
            transitions.reserveCapacity(resolvedSequence.count - 1)
            for idx in 1..<resolvedSequence.count {
                let prev = resolvedSequence[idx - 1]
                let curr = resolvedSequence[idx]
                let m = metrics(from: prev.rowIdx, to: curr.rowIdx)
                let step = openingStopCost(distance: curr.snapDist, corridorRadius: safeCorridor) + m.pairCost
                let unknown = (m.transition.keyCompatibility == nil && m.transition.tempoRelation == nil)
                transitions.append(
                    RouteTransitionDetail(
                        fromTrackID: map.rows[prev.rowIdx].trackID,
                        toTrackID: map.rows[curr.rowIdx].trackID,
                        cosineSimilarity: m.cosine,
                        harmonicTransition: m.transition,
                        isCompatibilityUnknown: unknown,
                        stepCost: step
                    )
                )
            }
        }

        let draft = RouteDraft(
            orderedIDs: orderedIDs,
            pinnedIndices: draftPinnedIndices,
            generation: generation
        )

        return PathSolution(
            draft: draft,
            stops: stopDetails,
            holeIndices: holeIndices,
            snapDistances: snapDistances,
            transitions: transitions,
            totalCost: best.totalCost,
            corridorRadius: safeCorridor,
            isApproximate: isApproximate,
            stationPoints: stationPoints
        )
    }

    // MARK: - Arc-Length Resampling & Spatial Ring Expansion

    internal static func resampleStrokeByArcLength(_ stroke: [SIMD2<Float>], count: Int) -> [SIMD2<Float>] {
        guard count > 0, let first = stroke.first else { return [] }
        if stroke.count == 1 || count == 1 {
            return Array(repeating: first, count: count)
        }

        var cumulative = [Double](repeating: 0.0, count: stroke.count)
        for i in 1..<stroke.count {
            let d = Double(distance(stroke[i - 1], stroke[i]))
            cumulative[i] = cumulative[i - 1] + d
        }
        let totalLength = cumulative[stroke.count - 1]
        if totalLength <= 1e-9 {
            return Array(repeating: first, count: count)
        }

        var stations: [SIMD2<Float>] = []
        stations.reserveCapacity(count)
        var segIdx = 0
        for s in 0..<count {
            let target = totalLength * Double(s) / Double(count - 1)
            while segIdx + 1 < stroke.count - 1 && cumulative[segIdx + 1] < target {
                segIdx += 1
            }
            let segStart = cumulative[segIdx]
            let segEnd = cumulative[segIdx + 1]
            let segLen = segEnd - segStart
            let t: Float = segLen > 1e-12 ? Float(min(1.0, max(0.0, (target - segStart) / segLen))) : 0.0
            let p0 = stroke[segIdx]
            let p1 = stroke[segIdx + 1]
            stations.append(p0 + (p1 - p0) * t)
        }
        return stations
    }

    private static func gatherCandidates(
        near point: SIMD2<Float>,
        in map: SoundMap,
        corridorRadius: Float,
        excludedRows: Set<Int>,
        limit: Int
    ) -> [(rowIdx: Int, distance: Float)] {
        let g = map.gridDimension
        guard g > 0, !map.rows.isEmpty else { return [] }

        let (centerX, centerY) = map.cellCoordinates(for: point)
        let maxRing = min(g - 1, Int(ceil(Double(corridorRadius) * Double(g))) + 1)
        let corridorSq = corridorRadius * corridorRadius
        var matches: [(rowIdx: Int, distance: Float)] = []

        func inspectCell(_ cx: Int, _ cy: Int) {
            for rowIdx in map.rowIndices(inCellX: cx, cellY: cy) {
                guard !excludedRows.contains(rowIdx) else { continue }
                let row = map.rows[rowIdx]
                guard row.isAvailable, !row.isSkippedInAutomation else { continue }
                let delta = map.positions[rowIdx] - point
                let distSq = delta.x * delta.x + delta.y * delta.y
                if distSq <= corridorSq + 1e-12 {
                    matches.append((rowIdx, distSq.squareRoot()))
                }
            }
        }

        for ring in 0...maxRing {
            if ring == 0 {
                inspectCell(centerX, centerY)
            } else {
                let minX = max(0, centerX - ring)
                let maxX = min(g - 1, centerX + ring)
                let minY = max(0, centerY - ring)
                let maxY = min(g - 1, centerY + ring)

                if centerY - ring >= 0 {
                    for x in minX...maxX { inspectCell(x, centerY - ring) }
                }
                if centerY + ring < g {
                    for x in minX...maxX { inspectCell(x, centerY + ring) }
                }
                if centerX - ring >= 0 {
                    let yStart = max(0, centerY - ring + 1)
                    let yEnd = min(g - 1, centerY + ring - 1)
                    if yStart <= yEnd {
                        for y in yStart...yEnd { inspectCell(centerX - ring, y) }
                    }
                }
                if centerX + ring < g {
                    let yStart = max(0, centerY - ring + 1)
                    let yEnd = min(g - 1, centerY + ring - 1)
                    if yStart <= yEnd {
                        for y in yStart...yEnd { inspectCell(centerX + ring, y) }
                    }
                }
            }

            // Early exit once we have `limit` candidates and the next ring's exact lower bound strictly exceeds our worst kept distance.
            let pointInsideUnitField = point.x >= 0.0 && point.x <= 1.0 && point.y >= 0.0 && point.y <= 1.0
            if pointInsideUnitField && matches.count >= limit {
                let nextRingLowerBound = Float(max(0, ring)) / Float(g)
                matches.sort { lhs, rhs in
                    let dL = Int64((Double(lhs.distance) * 1_000_000.0).rounded(.toNearestOrEven))
                    let dR = Int64((Double(rhs.distance) * 1_000_000.0).rounded(.toNearestOrEven))
                    if dL != dR { return dL < dR }
                    return lhs.rowIdx < rhs.rowIdx
                }
                if matches[limit - 1].distance < nextRingLowerBound - 1e-6 {
                    return Array(matches.prefix(limit))
                }
            }
        }

        matches.sort { lhs, rhs in
            let dL = Int64((Double(lhs.distance) * 1_000_000.0).rounded(.toNearestOrEven))
            let dR = Int64((Double(rhs.distance) * 1_000_000.0).rounded(.toNearestOrEven))
            if dL != dR { return dL < dR }
            return lhs.rowIdx < rhs.rowIdx
        }
        return Array(matches.prefix(limit))
    }

    @inline(__always)
    private static func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let d = a - b
        return (d.x * d.x + d.y * d.y).squareRoot()
    }
}
