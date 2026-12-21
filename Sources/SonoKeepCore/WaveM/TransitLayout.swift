import CoreGraphics
import Foundation

// MARK: - Wave M Scene III ("Session Lines") Railway Timetable Layout

/// Horizontal rail representing one entity in the Session Lines diagram.
public struct TransitLane: Codable, Sendable, Equatable, Hashable {
    public let laneIndex: Int
    public let entity: CreditID
    public let y: Double
    public let isFocusLane: Bool

    public init(laneIndex: Int, entity: CreditID, y: Double, isFocusLane: Bool) {
        self.laneIndex = laneIndex
        self.entity = entity
        self.y = y
        self.isFocusLane = isFocusLane
    }
}

/// Visual stop grammar encoding exact evidence strength without relying on color alone.
public enum TransitStopMarker: String, Codable, Sendable, CaseIterable, Hashable {
    /// Single station disc for a discography entry or route endpoint.
    case terminal
    /// Concentric double ring: both contributors credited on the exact same track ID.
    case doubleRing
    /// Two semicircles separated by a paper gap: two witness tracks on one confirmed edition.
    case splitSemicircles
    /// Dashed publication mark: shared label or label-scoped catalog prefix.
    case publicationDash
}

/// Monotonic release-year column (or Undated bay column) along the horizontal time axis.
public struct TransitColumn: Codable, Sendable, Equatable, Hashable {
    public let columnIndex: Int
    public let releaseYear: Int?
    public let subcolumnIndex: Int
    public let x: Double
    public let width: Double
    public let isUndatedBay: Bool

    public init(
        columnIndex: Int,
        releaseYear: Int?,
        subcolumnIndex: Int,
        x: Double,
        width: Double,
        isUndatedBay: Bool
    ) {
        self.columnIndex = columnIndex
        self.releaseYear = releaseYear
        self.subcolumnIndex = subcolumnIndex
        self.x = x
        self.width = width
        self.isUndatedBay = isUndatedBay
    }
}

/// Positioned station along the directed route with hit target and non-overlapping caption geometry.
public struct TransitStop: Codable, Sendable, Equatable, Hashable {
    /// 1-based directed route order independent of chronological year order.
    public let routeOrderNumber: Int
    public let trackID: UUID
    public let secondaryWitnessTrackID: UUID?
    public let laneIndex: Int
    public let secondaryLaneIndex: Int?
    public let columnIndex: Int
    public let releaseYear: Int?
    public let isUndated: Bool
    public let position: CGPoint
    public let discRadius: Double
    public let marker: TransitStopMarker
    /// `true` when the caption is relocated to the indexed margin to avoid crossing any rail or label.
    public let captionInMargin: Bool
    public let captionRect: CGRect
    /// At least 44×44 pt touch target centered on `position`.
    public let hitRect: CGRect

    public init(
        routeOrderNumber: Int,
        trackID: UUID,
        secondaryWitnessTrackID: UUID? = nil,
        laneIndex: Int,
        secondaryLaneIndex: Int? = nil,
        columnIndex: Int,
        releaseYear: Int?,
        isUndated: Bool,
        position: CGPoint,
        discRadius: Double = TransitLayout.stationDiscRadius,
        marker: TransitStopMarker,
        captionInMargin: Bool,
        captionRect: CGRect,
        hitRect: CGRect
    ) {
        self.routeOrderNumber = routeOrderNumber
        self.trackID = trackID
        self.secondaryWitnessTrackID = secondaryWitnessTrackID
        self.laneIndex = laneIndex
        self.secondaryLaneIndex = secondaryLaneIndex
        self.columnIndex = columnIndex
        self.releaseYear = releaseYear
        self.isUndated = isUndated
        self.position = position
        self.discRadius = discRadius
        self.marker = marker
        self.captionInMargin = captionInMargin
        self.captionRect = captionRect
        self.hitRect = hitRect
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(routeOrderNumber)
        hasher.combine(trackID)
        hasher.combine(secondaryWitnessTrackID)
        hasher.combine(laneIndex)
        hasher.combine(secondaryLaneIndex)
        hasher.combine(columnIndex)
        hasher.combine(releaseYear)
        hasher.combine(isUndated)
        hasher.combine(Double(position.x))
        hasher.combine(Double(position.y))
        hasher.combine(discRadius)
        hasher.combine(marker)
        hasher.combine(captionInMargin)
        hasher.combine(Double(captionRect.origin.x))
        hasher.combine(Double(captionRect.origin.y))
        hasher.combine(Double(captionRect.size.width))
        hasher.combine(Double(captionRect.size.height))
        hasher.combine(Double(hitRect.origin.x))
        hasher.combine(Double(hitRect.origin.y))
        hasher.combine(Double(hitRect.size.width))
        hasher.combine(Double(hitRect.size.height))
    }
}

/// Routed rail polyline using horizontal/vertical/45° segments and 6 pt elbow radii.
public struct TransitSegment: Codable, Sendable, Equatable, Hashable {
    public let laneIndex: Int
    public let entity: CreditID
    public let points: [CGPoint]
    public let elbowRadius: Double
    public let isDashed: Bool
    /// `true` when the directed transfer runs backward across chronological release years.
    public let isBackwardInTime: Bool

    public init(
        laneIndex: Int,
        entity: CreditID,
        points: [CGPoint],
        elbowRadius: Double = TransitLayout.elbowRadius,
        isDashed: Bool = false,
        isBackwardInTime: Bool = false
    ) {
        self.laneIndex = laneIndex
        self.entity = entity
        self.points = points
        self.elbowRadius = elbowRadius
        self.isDashed = isDashed
        self.isBackwardInTime = isBackwardInTime
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(laneIndex)
        hasher.combine(entity)
        hasher.combine(points.count)
        for pt in points {
            hasher.combine(Double(pt.x))
            hasher.combine(Double(pt.y))
        }
        hasher.combine(elbowRadius)
        hasher.combine(isDashed)
        hasher.combine(isBackwardInTime)
    }
}

/// Non-interchange crossing between two rails that share no witness — drawn with a 4 pt paper break and no circle.
public struct TransitBridge: Codable, Sendable, Equatable, Hashable {
    public let point: CGPoint
    public let overLaneIndex: Int
    public let underLaneIndex: Int
    public let paperBreakWidth: Double

    public init(
        point: CGPoint,
        overLaneIndex: Int,
        underLaneIndex: Int,
        paperBreakWidth: Double = TransitLayout.bridgePaperBreakWidth
    ) {
        self.point = point
        self.overLaneIndex = overLaneIndex
        self.underLaneIndex = underLaneIndex
        self.paperBreakWidth = paperBreakWidth
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Double(point.x))
        hasher.combine(Double(point.y))
        hasher.combine(overLaneIndex)
        hasher.combine(underLaneIndex)
        hasher.combine(paperBreakWidth)
    }
}

/// Complete platform-agnostic railway geometry for Session Lines (Section 3.III.5).
public struct TransitPlan: Codable, Sendable, Equatable, Hashable {
    public let lanes: [TransitLane]
    public let columns: [TransitColumn]
    public let stops: [TransitStop]
    public let segments: [TransitSegment]
    public let bridges: [TransitBridge]
    /// Directed route reading order for VoiceOver and sortable itinerary export.
    public let readingOrderTrackIDs: [UUID]
    /// Additional entities omitted when `laneLimit` truncates the visible rails.
    public let offscreenContinuationEntities: [CreditID]
    public let canvasSize: CGSize
    public let hasUndatedBay: Bool

    public init(
        lanes: [TransitLane],
        columns: [TransitColumn],
        stops: [TransitStop],
        segments: [TransitSegment],
        bridges: [TransitBridge],
        readingOrderTrackIDs: [UUID],
        offscreenContinuationEntities: [CreditID],
        canvasSize: CGSize,
        hasUndatedBay: Bool
    ) {
        self.lanes = lanes
        self.columns = columns
        self.stops = stops
        self.segments = segments
        self.bridges = bridges
        self.readingOrderTrackIDs = readingOrderTrackIDs
        self.offscreenContinuationEntities = offscreenContinuationEntities
        self.canvasSize = canvasSize
        self.hasUndatedBay = hasUndatedBay
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(lanes)
        hasher.combine(columns)
        hasher.combine(stops)
        hasher.combine(segments)
        hasher.combine(bridges)
        hasher.combine(readingOrderTrackIDs)
        hasher.combine(offscreenContinuationEntities)
        hasher.combine(Double(canvasSize.width))
        hasher.combine(Double(canvasSize.height))
        hasher.combine(hasUndatedBay)
    }
}

/// Pure deterministic layout engine for Session Lines railway diagrams (Section 3.III.5).
///
/// - At most 4 lanes on Mac / regular iPad, 2 on compact widths.
/// - Focus lane pinned; enumerates at most 24 lane permutations minimizing crossings -> bends -> displacement.
/// - Monotonic release-year columns with equal-year subcolumns and a separate Undated bay.
/// - 16 pt pitch grid, 45° diagonal turns, 6 pt elbow radius, 8 pt station discs, >= 84 pt label advance.
/// - Non-witness crossings emit 4 pt paper-break bridges with no interchange circle.
/// - Directed route numbering is preserved even when a route runs backward in release years.
public enum TransitLayout: Sendable {
    public static let pitchGrid: Double = 16.0
    public static let elbowRadius: Double = 6.0
    public static let stationDiscDiameter: Double = 8.0
    public static let stationDiscRadius: Double = 4.0
    public static let minimumLabelAdvance: Double = 84.0
    public static let maximumInlineCaptionWidth: Double = 200.0
    public static let bridgePaperBreakWidth: Double = 4.0
    public static let lanePitch: Double = 64.0 // 4 × 16 pt pitch grid
    public static let topMargin: Double = 48.0
    public static let leadingMargin: Double = 48.0
    public static let undatedBayGap: Double = 32.0
    public static let minimumTouchTarget: Double = 44.0

    public static func arrange(
        _ result: ThreadResult,
        laneLimit: Int = 4,
        captionWidths: [UUID: Double] = [:]
    ) -> TransitPlan {
        let clampedLimit = max(1, min(4, laneLimit))
        let focusEntity = result.query.start

        // 1. Collect ordered unique entities participating in this result.
        var allEntities: [CreditID] = [focusEntity]
        func registerEntity(_ e: CreditID) {
            if !allEntities.contains(e) {
                allEntities.append(e)
            }
        }
        if !result.transfers.isEmpty {
            for t in result.transfers {
                registerEntity(t.fromEntity)
                if let pub = t.viaPublication {
                    registerEntity(pub)
                }
                registerEntity(t.toEntity)
            }
        } else {
            for rec in result.recurringContributors {
                registerEntity(rec.entity)
            }
        }

        let visibleEntities = Array(allEntities.prefix(clampedLimit))
        let offscreenEntities = Array(allEntities.dropFirst(clampedLimit))

        // 2. Build abstract route stops before assigning lane Y coordinates.
        struct AbstractStop {
            let routeOrderNumber: Int
            let trackID: UUID
            let secondaryTrackID: UUID?
            let primaryEntity: CreditID
            let secondaryEntity: CreditID?
            let releaseYear: Int?
            let marker: TransitStopMarker
            let isDashed: Bool
        }

        var abstractStops: [AbstractStop] = []
        if !result.transfers.isEmpty {
            for (idx, transfer) in result.transfers.enumerated() {
                let primaryTrack = transfer.witnessTrackIDs.first ?? transfer.fromOccurrence.trackID
                let secondaryTrack: UUID? = transfer.witnessTrackIDs.count > 1 ? transfer.witnessTrackIDs[1] : nil
                let marker: TransitStopMarker
                switch transfer.kind {
                case .sameTrack: marker = .doubleRing
                case .sameEditionSplit: marker = .splitSemicircles
                case .publication: marker = .publicationDash
                }
                abstractStops.append(
                    AbstractStop(
                        routeOrderNumber: idx + 1,
                        trackID: primaryTrack,
                        secondaryTrackID: secondaryTrack,
                        primaryEntity: transfer.fromEntity,
                        secondaryEntity: transfer.toEntity,
                        releaseYear: transfer.releaseYear,
                        marker: marker,
                        isDashed: transfer.kind == .publication
                    )
                )
            }
        } else {
            var seenTracks = Set<UUID>()
            for occ in result.discographyOccurrences {
                guard seenTracks.insert(occ.trackID).inserted else { continue }
                abstractStops.append(
                    AbstractStop(
                        routeOrderNumber: abstractStops.count + 1,
                        trackID: occ.trackID,
                        secondaryTrackID: nil,
                        primaryEntity: focusEntity,
                        secondaryEntity: nil,
                        releaseYear: occ.releaseYear,
                        marker: .terminal,
                        isDashed: false
                    )
                )
            }
        }

        // Handle empty result cleanly with a single focus lane.
        if abstractStops.isEmpty {
            let focusLane = TransitLane(
                laneIndex: 0,
                entity: focusEntity,
                y: topMargin,
                isFocusLane: true
            )
            return TransitPlan(
                lanes: [focusLane],
                columns: [],
                stops: [],
                segments: [],
                bridges: [],
                readingOrderTrackIDs: [],
                offscreenContinuationEntities: offscreenEntities,
                canvasSize: CGSize(width: leadingMargin * 2.0 + minimumLabelAdvance, height: topMargin * 2.0),
                hasUndatedBay: false
            )
        }

        // 3. Assign monotonic Year columns (equal years fan into subcolumns) + separate Undated bay.
        let datedIndices = abstractStops.indices.filter { abstractStops[$0].releaseYear != nil }
        let undatedIndices = abstractStops.indices.filter { abstractStops[$0].releaseYear == nil }
        let hasUndatedBay = !undatedIndices.isEmpty

        let sortedDated = datedIndices.sorted { a, b in
            let ya = abstractStops[a].releaseYear!
            let yb = abstractStops[b].releaseYear!
            if ya != yb { return ya < yb }
            return abstractStops[a].routeOrderNumber < abstractStops[b].routeOrderNumber
        }
        let sortedUndated = undatedIndices.sorted {
            abstractStops[$0].routeOrderNumber < abstractStops[$1].routeOrderNumber
        }

        struct ColumnSpec {
            let stopIndex: Int
            let year: Int?
            let subcolumnIndex: Int
            let isUndated: Bool
        }
        var colSpecs: [ColumnSpec] = []
        var yearSubCounter: [Int: Int] = [:]
        for stopIdx in sortedDated {
            let yr = abstractStops[stopIdx].releaseYear!
            let sub = yearSubCounter[yr, default: 0]
            yearSubCounter[yr] = sub + 1
            colSpecs.append(ColumnSpec(stopIndex: stopIdx, year: yr, subcolumnIndex: sub, isUndated: false))
        }
        for (uSub, stopIdx) in sortedUndated.enumerated() {
            colSpecs.append(ColumnSpec(stopIndex: stopIdx, year: nil, subcolumnIndex: uSub, isUndated: true))
        }

        var columns: [TransitColumn] = []
        columns.reserveCapacity(colSpecs.count)
        var columnByStopIndex = [Int](repeating: 0, count: abstractStops.count)
        var captionInMarginByStop = [Bool](repeating: false, count: abstractStops.count)
        var cursorX = leadingMargin

        for (colIdx, spec) in colSpecs.enumerated() {
            if spec.isUndated && spec.subcolumnIndex == 0 && !sortedDated.isEmpty {
                cursorX += undatedBayGap
            }
            let stop = abstractStops[spec.stopIndex]
            let rawWidth = captionWidths[stop.trackID].flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? minimumLabelAdvance
            let moveToMargin = rawWidth > maximumInlineCaptionWidth
            captionInMarginByStop[spec.stopIndex] = moveToMargin
            let effectiveCaptionW = moveToMargin ? minimumLabelAdvance : rawWidth
            let rawAdvance = max(minimumLabelAdvance, effectiveCaptionW + pitchGrid)
            let snappedWidth = ceil(rawAdvance / pitchGrid) * pitchGrid

            columns.append(
                TransitColumn(
                    columnIndex: colIdx,
                    releaseYear: spec.year,
                    subcolumnIndex: spec.subcolumnIndex,
                    x: cursorX,
                    width: snappedWidth,
                    isUndatedBay: spec.isUndated
                )
            )
            columnByStopIndex[spec.stopIndex] = colIdx
            cursorX += snappedWidth
        }

        // 4. Pin focus lane at index 0 and enumerate <= 24 permutations of remaining visible lanes,
        //    minimizing (crossings, bends, displacement) with stable tie-breaking.
        let nonFocus = Array(visibleEntities.dropFirst())
        let nonFocusPerms = permutations(of: nonFocus, limit: 24)
        var bestOrder = visibleEntities
        var bestScore = (crossings: Int.max, bends: Int.max, displacement: Int.max)

        struct TransferSpan {
            let fromX: Double
            let toX: Double
            let fromEntity: CreditID
            let toEntity: CreditID
            let stopIdxA: Int
            let stopIdxB: Int
        }
        var routeSpans: [TransferSpan] = []
        if abstractStops.count >= 2 {
            for i in 0..<(abstractStops.count - 1) {
                let a = abstractStops[i]
                let b = abstractStops[i + 1]
                let xA = columns[columnByStopIndex[i]].x
                let xB = columns[columnByStopIndex[i + 1]].x
                routeSpans.append(
                    TransferSpan(
                        fromX: xA,
                        toX: xB,
                        fromEntity: a.secondaryEntity ?? a.primaryEntity,
                        toEntity: b.primaryEntity,
                        stopIdxA: i,
                        stopIdxB: i + 1
                    )
                )
            }
        }

        for perm in nonFocusPerms {
            let candidateOrder = [focusEntity] + perm
            var laneOf: [CreditID: Int] = [:]
            for (idx, entity) in candidateOrder.enumerated() {
                laneOf[entity] = idx
            }

            var bends = 0
            var displacement = 0
            // Vertical interchange spans at each transfer stop + route transitions.
            var testEdges: [(x1: Double, y1: Int, x2: Double, y2: Int, id: Int)] = []
            for (i, stop) in abstractStops.enumerated() {
                let x = columns[columnByStopIndex[i]].x
                let l1 = laneOf[stop.primaryEntity] ?? 0
                if let sec = stop.secondaryEntity, let l2 = laneOf[sec], l2 != l1 {
                    bends += 1
                    displacement += abs(l2 - l1)
                    testEdges.append((x, l1, x, l2, i))
                }
            }
            for (idx, span) in routeSpans.enumerated() {
                let l1 = laneOf[span.fromEntity] ?? 0
                let l2 = laneOf[span.toEntity] ?? 0
                if l1 != l2 {
                    bends += 2
                    displacement += abs(l2 - l1)
                }
                testEdges.append((span.fromX, l1, span.toX, l2, 10_000 + idx))
            }

            // Count non-endpoint pairwise crossings.
            var crossings = 0
            for i in 0..<testEdges.count {
                let e1 = testEdges[i]
                for j in (i + 1)..<testEdges.count {
                    let e2 = testEdges[j]
                    if segmentsStrictlyCross(
                        p1: CGPoint(x: e1.x1, y: Double(e1.y1) * lanePitch),
                        p2: CGPoint(x: e1.x2, y: Double(e1.y2) * lanePitch),
                        p3: CGPoint(x: e2.x1, y: Double(e2.y1) * lanePitch),
                        p4: CGPoint(x: e2.x2, y: Double(e2.y2) * lanePitch)
                    ) != nil {
                        crossings += 1
                    }
                }
            }

            let score = (crossings: crossings, bends: bends, displacement: displacement)
            if score < bestScore {
                bestScore = score
                bestOrder = candidateOrder
            }
        }

        // 5. Materialize lanes aligned to the 16 pt pitch grid.
        var laneIndexByEntity: [CreditID: Int] = [:]
        var lanes: [TransitLane] = []
        lanes.reserveCapacity(bestOrder.count)
        for (idx, entity) in bestOrder.enumerated() {
            laneIndexByEntity[entity] = idx
            let y = snapToPitch(topMargin + Double(idx) * lanePitch)
            lanes.append(
                TransitLane(
                    laneIndex: idx,
                    entity: entity,
                    y: y,
                    isFocusLane: idx == 0
                )
            )
        }

        // 6. Materialize stops with non-overlapping captions and >= 44×44 hit targets.
        var stops: [TransitStop] = []
        stops.reserveCapacity(abstractStops.count)
        var usedCaptionRects: [CGRect] = []
        var stopPositionByIndex: [CGPoint] = []
        stopPositionByIndex.reserveCapacity(abstractStops.count)

        for (i, absStop) in abstractStops.enumerated() {
            let colIdx = columnByStopIndex[i]
            let col = columns[colIdx]
            let primaryLane = laneIndexByEntity[absStop.primaryEntity] ?? 0
            let secondaryLane = absStop.secondaryEntity.flatMap { laneIndexByEntity[$0] }
            let pos = CGPoint(x: col.x, y: lanes[primaryLane].y)
            stopPositionByIndex.append(pos)

            let rawWidth = captionWidths[absStop.trackID].flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? minimumLabelAdvance
            let capWidth = min(maximumInlineCaptionWidth, max(48.0, rawWidth))
            let capHeight = 18.0
            let proposedRect = CGRect(
                x: pos.x - capWidth * 0.5,
                y: pos.y + stationDiscRadius + 8.0,
                width: capWidth,
                height: capHeight
            )
            let collides = usedCaptionRects.contains { $0.intersects(proposedRect) }
            let inMargin = captionInMarginByStop[i] || collides
            if !inMargin {
                usedCaptionRects.append(proposedRect)
            }
            let hitRect = CGRect(
                x: pos.x - minimumTouchTarget * 0.5,
                y: pos.y - minimumTouchTarget * 0.5,
                width: minimumTouchTarget,
                height: minimumTouchTarget
            )

            stops.append(
                TransitStop(
                    routeOrderNumber: absStop.routeOrderNumber,
                    trackID: absStop.trackID,
                    secondaryWitnessTrackID: absStop.secondaryTrackID,
                    laneIndex: primaryLane,
                    secondaryLaneIndex: secondaryLane,
                    columnIndex: colIdx,
                    releaseYear: absStop.releaseYear,
                    isUndated: absStop.releaseYear == nil,
                    position: pos,
                    discRadius: stationDiscRadius,
                    marker: absStop.marker,
                    captionInMargin: inMargin,
                    captionRect: proposedRect,
                    hitRect: hitRect
                )
            )
        }

        // 7. Build 45°-routed rail segments for each visible lane and directed transfers.
        var segments: [TransitSegment] = []

        // Continuous horizontal baseline per visible lane spanning its participating stops.
        var xsByLane: [Int: [Double]] = [:]
        for stop in stops {
            xsByLane[stop.laneIndex, default: []].append(Double(stop.position.x))
            if let sec = stop.secondaryLaneIndex {
                xsByLane[sec, default: []].append(Double(stop.position.x))
            }
        }
        for lane in lanes {
            guard let xs = xsByLane[lane.laneIndex],
                  let minX = xs.min(),
                  let maxX = xs.max(),
                  maxX > minX else { continue }
            segments.append(
                TransitSegment(
                    laneIndex: lane.laneIndex,
                    entity: lane.entity,
                    points: [CGPoint(x: minX, y: lane.y), CGPoint(x: maxX, y: lane.y)],
                    elbowRadius: elbowRadius,
                    isDashed: lane.entity.kind == .label || lane.entity.kind == .catalogSeries,
                    isBackwardInTime: false
                )
            )
        }

        // Directed transfer connectors using strictly horizontal / vertical / 45° diagonal legs.
        for (idx, stop) in stops.enumerated() {
            let absStop = abstractStops[idx]
            if let secLane = stop.secondaryLaneIndex, secLane != stop.laneIndex {
                let pStart = CGPoint(x: Double(stop.position.x), y: lanes[stop.laneIndex].y)
                let pEnd = CGPoint(x: Double(stop.position.x), y: lanes[secLane].y)
                segments.append(
                    TransitSegment(
                        laneIndex: secLane,
                        entity: absStop.secondaryEntity ?? lanes[secLane].entity,
                        points: [pStart, pEnd],
                        elbowRadius: elbowRadius,
                        isDashed: absStop.isDashed,
                        isBackwardInTime: false
                    )
                )
            }
            if idx + 1 < stops.count {
                let nextStop = stops[idx + 1]
                let fromLane = stop.secondaryLaneIndex ?? stop.laneIndex
                let toLane = nextStop.laneIndex
                let p1 = CGPoint(x: Double(stop.position.x), y: lanes[fromLane].y)
                let p2 = CGPoint(x: Double(nextStop.position.x), y: lanes[toLane].y)
                let isBackward: Bool
                if let y1 = stop.releaseYear, let y2 = nextStop.releaseYear {
                    isBackward = y2 < y1
                } else {
                    isBackward = Double(p2.x) < Double(p1.x)
                }
                let routedPoints = routeFortyFiveDegrees(from: p1, to: p2)
                segments.append(
                    TransitSegment(
                        laneIndex: toLane,
                        entity: lanes[toLane].entity,
                        points: routedPoints,
                        elbowRadius: elbowRadius,
                        isDashed: abstractStops[idx + 1].isDashed,
                        isBackwardInTime: isBackward
                    )
                )
            }
        }

        // 8. Detect non-witness crossings between distinct lanes and emit 4 pt paper-break bridges.
        let stopPositions = stops.map(\.position)
        var bridges: [TransitBridge] = []
        var seenBridgeKeys = Set<String>()

        for i in 0..<segments.count {
            let segA = segments[i]
            guard segA.points.count >= 2 else { continue }
            for j in (i + 1)..<segments.count {
                let segB = segments[j]
                guard segB.points.count >= 2, segA.laneIndex != segB.laneIndex else { continue }
                for aIdx in 0..<(segA.points.count - 1) {
                    let a1 = segA.points[aIdx]
                    let a2 = segA.points[aIdx + 1]
                    for bIdx in 0..<(segB.points.count - 1) {
                        let b1 = segB.points[bIdx]
                        let b2 = segB.points[bIdx + 1]
                        guard let pt = segmentsStrictlyCross(p1: a1, p2: a2, p3: b1, p4: b2) else {
                            continue
                        }
                        // Suppress bridge if crossing sits on an actual shared station witness.
                        let isWitnessStation = stopPositions.contains { sp in
                            hypot(Double(sp.x - pt.x), Double(sp.y - pt.y)) <= stationDiscDiameter
                        }
                        guard !isWitnessStation else { continue }
                        let key = "\(Int((Double(pt.x) * 10).rounded()))|\(Int((Double(pt.y) * 10).rounded()))"
                        if seenBridgeKeys.insert(key).inserted {
                            let over = min(segA.laneIndex, segB.laneIndex)
                            let under = max(segA.laneIndex, segB.laneIndex)
                            bridges.append(
                                TransitBridge(
                                    point: pt,
                                    overLaneIndex: over,
                                    underLaneIndex: under,
                                    paperBreakWidth: bridgePaperBreakWidth
                                )
                            )
                        }
                    }
                }
            }
        }

        let readingOrder = result.orderedWitnessTrackIDs.isEmpty
            ? stops.map(\.trackID)
            : result.orderedWitnessTrackIDs

        let totalWidth = max(leadingMargin * 2.0 + minimumLabelAdvance, cursorX + leadingMargin)
        let totalHeight = topMargin * 2.0 + Double(max(0, lanes.count - 1)) * lanePitch + 40.0

        return TransitPlan(
            lanes: lanes,
            columns: columns,
            stops: stops,
            segments: segments,
            bridges: bridges,
            readingOrderTrackIDs: readingOrder,
            offscreenContinuationEntities: offscreenEntities,
            canvasSize: CGSize(width: totalWidth, height: totalHeight),
            hasUndatedBay: hasUndatedBay
        )
    }

    // MARK: - Geometry Helpers

    private static func snapToPitch(_ value: Double) -> Double {
        (value / pitchGrid).rounded() * pitchGrid
    }

    /// Routes from `p1` to `p2` using horizontal, vertical, and exact 45° diagonal legs.
    internal static func routeFortyFiveDegrees(from p1: CGPoint, to p2: CGPoint) -> [CGPoint] {
        let dx = Double(p2.x - p1.x)
        let dy = Double(p2.y - p1.y)
        if abs(dy) <= 1e-6 || abs(dx) <= 1e-6 {
            return [p1, p2]
        }
        let absDX = abs(dx)
        let absDY = abs(dy)
        let signX = dx >= 0 ? 1.0 : -1.0
        let signY = dy >= 0 ? 1.0 : -1.0

        if absDX >= absDY {
            // Horizontal -> 45° diagonal of run `absDY` -> horizontal.
            let midX = 0.5 * Double(p1.x + p2.x)
            let halfDiag = 0.5 * absDY
            let bend1 = CGPoint(x: midX - signX * halfDiag, y: Double(p1.y))
            let bend2 = CGPoint(x: midX + signX * halfDiag, y: Double(p2.y))
            return [p1, bend1, bend2, p2]
        } else {
            // 45° diagonal of run `absDX` -> vertical finish.
            let bend = CGPoint(x: Double(p2.x), y: Double(p1.y) + signY * absDX)
            return [p1, bend, p2]
        }
    }

    /// Strict interior intersection between two 2D line segments (ignoring shared endpoints).
    internal static func segmentsStrictlyCross(
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint,
        p4: CGPoint
    ) -> CGPoint? {
        let x1 = Double(p1.x), y1 = Double(p1.y)
        let x2 = Double(p2.x), y2 = Double(p2.y)
        let x3 = Double(p3.x), y3 = Double(p3.y)
        let x4 = Double(p4.x), y4 = Double(p4.y)

        let denom = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
        guard abs(denom) > 1e-9 else { return nil }

        let t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / denom
        let u = -((x1 - x2) * (y1 - y3) - (y1 - y2) * (x1 - x3)) / denom

        let eps = 1e-4
        guard t > eps && t < 1.0 - eps && u > eps && u < 1.0 - eps else {
            return nil
        }
        return CGPoint(x: x1 + t * (x2 - x1), y: y1 + t * (y2 - y1))
    }

    private static func permutations<T>(of items: [T], limit: Int) -> [[T]] {
        guard !items.isEmpty else { return [[]] }
        var result: [[T]] = []
        var working = items

        func backtrack(_ start: Int) {
            if result.count >= limit { return }
            if start == working.count {
                result.append(working)
                return
            }
            for i in start..<working.count {
                working.swapAt(start, i)
                backtrack(start + 1)
                working.swapAt(start, i)
                if result.count >= limit { return }
            }
        }
        backtrack(0)
        return result
    }
}
