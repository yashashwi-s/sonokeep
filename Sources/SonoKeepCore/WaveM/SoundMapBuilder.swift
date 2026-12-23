import Accelerate
import Foundation

// MARK: - Wave M Scene I ("Sound Map") Cartography, Weighted PCA & Marching Squares

/// Deterministic comparison of two UUIDs by their 16 big-endian RFC 4122 bytes
/// (matching uppercase hex `uuidString` order with zero string allocations).
internal func compareUUIDBytes(_ lhs: UUID, _ rhs: UUID) -> Int {
    let a = lhs.uuid
    let b = rhs.uuid
    if a.0 != b.0 { return a.0 < b.0 ? -1 : 1 }
    if a.1 != b.1 { return a.1 < b.1 ? -1 : 1 }
    if a.2 != b.2 { return a.2 < b.2 ? -1 : 1 }
    if a.3 != b.3 { return a.3 < b.3 ? -1 : 1 }
    if a.4 != b.4 { return a.4 < b.4 ? -1 : 1 }
    if a.5 != b.5 { return a.5 < b.5 ? -1 : 1 }
    if a.6 != b.6 { return a.6 < b.6 ? -1 : 1 }
    if a.7 != b.7 { return a.7 < b.7 ? -1 : 1 }
    if a.8 != b.8 { return a.8 < b.8 ? -1 : 1 }
    if a.9 != b.9 { return a.9 < b.9 ? -1 : 1 }
    if a.10 != b.10 { return a.10 < b.10 ? -1 : 1 }
    if a.11 != b.11 { return a.11 < b.11 ? -1 : 1 }
    if a.12 != b.12 { return a.12 < b.12 ? -1 : 1 }
    if a.13 != b.13 { return a.13 < b.13 ? -1 : 1 }
    if a.14 != b.14 { return a.14 < b.14 ? -1 : 1 }
    if a.15 != b.15 { return a.15 < b.15 ? -1 : 1 }
    return 0
}

/// Revision-tracked scalar measurements persisted in `map_measurements` (Section 3.I.2).
public struct MapMeasurementRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let currentAnalyzerVersion: Int = 1

    public let trackID: UUID
    public let fileSize: Int64
    public let modificationTime: Double
    public let cueStartSeconds: Double?
    public let cueEndSeconds: Double?
    public let analyzerVersion: Int
    public let centroidHz: Double?
    public let tiltDBPerOctave: Double?
    public let measuredDR: Double?
    public let fingerprintVersion: Int?

    public var id: UUID { trackID }

    public init(
        trackID: UUID,
        fileSize: Int64,
        modificationTime: Double,
        cueStartSeconds: Double? = nil,
        cueEndSeconds: Double? = nil,
        analyzerVersion: Int = MapMeasurementRecord.currentAnalyzerVersion,
        centroidHz: Double? = nil,
        tiltDBPerOctave: Double? = nil,
        measuredDR: Double? = nil,
        fingerprintVersion: Int? = nil
    ) {
        self.trackID = trackID
        self.fileSize = fileSize
        self.modificationTime = modificationTime.isFinite ? modificationTime : 0.0
        self.cueStartSeconds = cueStartSeconds.flatMap { $0.isFinite ? $0 : nil }
        self.cueEndSeconds = cueEndSeconds.flatMap { $0.isFinite ? $0 : nil }
        self.analyzerVersion = analyzerVersion
        self.centroidHz = centroidHz.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
        self.tiltDBPerOctave = tiltDBPerOctave.flatMap { $0.isFinite ? $0 : nil }
        self.measuredDR = measuredDR.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
        self.fingerprintVersion = fingerprintVersion
    }

    /// Returns `true` when file revision and CUE bounds match the target track.
    public func matchesRevision(
        fileSize: Int64,
        modificationTime: Double,
        cueStartSeconds: Double?,
        cueEndSeconds: Double?,
        minimumAnalyzerVersion: Int = MapMeasurementRecord.currentAnalyzerVersion
    ) -> Bool {
        guard self.fileSize == fileSize,
              abs(self.modificationTime - modificationTime) < 1.0,
              self.analyzerVersion >= minimumAnalyzerVersion else {
            return false
        }
        return Self.optionalTimeMatches(self.cueStartSeconds, cueStartSeconds)
            && Self.optionalTimeMatches(self.cueEndSeconds, cueEndSeconds)
    }

    private static func optionalTimeMatches(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let lhs?, let rhs?): return abs(lhs - rhs) < 0.01
        default: return false
        }
    }

    /// Computes spectral tilt (dB/octave) as the least-squares slope of valid ISO 1/3-octave LTAS bands
    /// against `log2(f / 1000)` over 125 Hz – 8 kHz strictly below Nyquist, excluding floor values,
    /// requiring at least 6 distinct valid bands (Section 3.I.2).
    public static func computeSpectralTilt(
        ltasThirdOctaveDB: [Double],
        sampleRate: Double,
        floorDB: Double = MasterFingerprint.levelFloorDB
    ) -> Double? {
        guard sampleRate.isFinite, sampleRate > 0.0, !ltasThirdOctaveDB.isEmpty else {
            return nil
        }
        let nyquist = sampleRate * 0.5
        let candidateIndices = ThirdOctaveBands.indices(from: 125.0, through: 8_000.0)
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(candidateIndices.count)
        ys.reserveCapacity(candidateIndices.count)

        for idx in candidateIndices {
            guard idx < ltasThirdOctaveDB.count else { continue }
            let centerHz = ThirdOctaveBands.exactCenterHz(index: idx)
            guard centerHz < nyquist else { continue }
            let db = ltasThirdOctaveDB[idx]
            guard db.isFinite, db > floorDB + 0.5 else { continue }
            xs.append(ThirdOctaveBands.octavesFromReference(index: idx))
            ys.append(db)
        }

        guard xs.count >= 6 else { return nil }
        let n = Double(xs.count)
        let meanX = xs.reduce(0.0, +) / n
        let meanY = ys.reduce(0.0, +) / n
        var num = 0.0
        var den = 0.0
        for i in 0..<xs.count {
            let dx = xs[i] - meanX
            num += dx * (ys[i] - meanY)
            den += dx * dx
        }
        guard den > 1e-12 else { return nil }
        return num / den
    }
}

/// Measurement status of a track entering the Sound Map pipeline.
public enum MapRowProvenance: String, Codable, Sendable, CaseIterable, Hashable {
    /// Fresh revision-verified measurements and sonic vector.
    case measured
    /// Unversioned legacy `sonic_features` row whose `analyzed_at >= date_modified`.
    case provisional
    /// Excluded from projection because audio identity, CUE bounds, or analyzer revision changed.
    case stale
    /// Missing or invalid sonic feature vector.
    case unmapped
}

/// Compact per-track input to `SoundMapBuilder.build(_:basis:)`.
public struct MapRow: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let trackID: UUID
    public let vector: SonicFeatureVector?
    public let provenance: MapRowProvenance
    public let isAvailable: Bool
    public let isSkippedInAutomation: Bool
    public let dynamicRangeDR: Double?
    public let centroidHz: Double?
    public let tiltDBPerOctave: Double?
    public let brightnessProxy: Double?
    public let energyProxy: Double?
    public let harmonicProfile: HarmonicTrackProfile
    public let artistKey: String
    public let recordingID: String?
    public let cueTrackNumber: Int?

    public var id: UUID { trackID }

    public init(
        trackID: UUID,
        vector: SonicFeatureVector?,
        provenance: MapRowProvenance = .measured,
        isAvailable: Bool = true,
        isSkippedInAutomation: Bool = false,
        dynamicRangeDR: Double? = nil,
        centroidHz: Double? = nil,
        tiltDBPerOctave: Double? = nil,
        brightnessProxy: Double? = nil,
        energyProxy: Double? = nil,
        harmonicProfile: HarmonicTrackProfile? = nil,
        artistKey: String = "",
        recordingID: String? = nil,
        cueTrackNumber: Int? = nil
    ) {
        self.trackID = trackID
        self.vector = vector
        self.provenance = provenance
        self.isAvailable = isAvailable
        self.isSkippedInAutomation = isSkippedInAutomation
        self.dynamicRangeDR = dynamicRangeDR.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
        self.centroidHz = centroidHz.flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
        self.tiltDBPerOctave = tiltDBPerOctave.flatMap { $0.isFinite ? $0 : nil }
        self.brightnessProxy = brightnessProxy.flatMap { $0.isFinite ? $0 : nil }
            ?? vector.map { Double($0.values[12]) }
        self.energyProxy = energyProxy.flatMap { $0.isFinite ? $0 : nil }
            ?? vector.map { Double($0.values[22]) }
        self.harmonicProfile = harmonicProfile ?? HarmonicTrackProfile(
            trackID: trackID,
            key: nil,
            keyConfidence: 0.0,
            bpm: nil,
            bpmConfidence: 0.0,
            energy: Double(vector?.values[22] ?? 0.5)
        )
        self.artistKey = artistKey
        self.recordingID = recordingID?.isEmpty == true ? nil : recordingID
        self.cueTrackNumber = cueTrackNumber
    }

    internal var hasValidVector: Bool {
        guard let v = vector, v.values.count == SonicFeatureVector.dimension else { return false }
        guard v.values.allSatisfy(\.isFinite) else { return false }
        return v.isNonZero
    }
}

/// Signed loading of one active feature onto a principal component axis.
public struct MapFeatureLoading: Codable, Sendable, Equatable, Hashable {
    public let featureIndex: Int
    public let featureName: String
    public let loading: Double

    public init(featureIndex: Int, featureName: String, loading: Double) {
        self.featureIndex = featureIndex
        self.featureName = featureName
        self.loading = loading
    }
}

/// Library-relative axis descriptor produced by PCA or literal Brightness × Energy projection.
public struct SoundMapAxisDescriptor: Codable, Sendable, Equatable, Hashable {
    public let label: String
    public let varianceRetained: Double
    public let brightnessCorrelation: Double
    public let energyCorrelation: Double
    public let dominantLoadings: [MapFeatureLoading]

    public init(
        label: String,
        varianceRetained: Double,
        brightnessCorrelation: Double,
        energyCorrelation: Double,
        dominantLoadings: [MapFeatureLoading]
    ) {
        self.label = label
        self.varianceRetained = varianceRetained
        self.brightnessCorrelation = brightnessCorrelation
        self.energyCorrelation = energyCorrelation
        self.dominantLoadings = dominantLoadings
    }
}

/// Session-locked PCA basis, origin, and uniform square-pixel scale so incremental additions project
/// into a stable coordinate frame until an explicit Refit.
public struct MapBasis: Codable, Sendable, Equatable, Hashable {
    public let activeColumns: [Int]
    public let columnMeans: [Double]
    public let columnStdDevs: [Double]
    public let standardizedRecenterMeans: [Double]
    public let columnWeights: [Double]
    public let useLogCentroidColumn: Bool
    public let pc1Vector: [Double]
    public let pc2Vector: [Double]
    public let rank: Int
    public let origin: SIMD2<Float>
    public let scale: Float
    public let totalVarianceRetained: Double
    public let xAxis: SoundMapAxisDescriptor
    public let yAxis: SoundMapAxisDescriptor
    public let isLiteralBrightnessEnergy: Bool

    public init(
        activeColumns: [Int],
        columnMeans: [Double],
        columnStdDevs: [Double],
        standardizedRecenterMeans: [Double],
        columnWeights: [Double],
        useLogCentroidColumn: Bool,
        pc1Vector: [Double],
        pc2Vector: [Double],
        rank: Int,
        origin: SIMD2<Float>,
        scale: Float,
        totalVarianceRetained: Double,
        xAxis: SoundMapAxisDescriptor,
        yAxis: SoundMapAxisDescriptor,
        isLiteralBrightnessEnergy: Bool = false
    ) {
        self.activeColumns = activeColumns
        self.columnMeans = columnMeans
        self.columnStdDevs = columnStdDevs
        self.standardizedRecenterMeans = standardizedRecenterMeans
        self.columnWeights = columnWeights
        self.useLogCentroidColumn = useLogCentroidColumn
        self.pc1Vector = pc1Vector
        self.pc2Vector = pc2Vector
        self.rank = rank
        self.origin = origin
        self.scale = scale
        self.totalVarianceRetained = totalVarianceRetained
        self.xAxis = xAxis
        self.yAxis = yAxis
        self.isLiteralBrightnessEnergy = isLiteralBrightnessEnergy
    }
}

/// Exhaustive coverage breakdown whose counts sum to `totalTracks`.
public struct SoundMapCoverage: Codable, Sendable, Equatable, Hashable {
    public let totalTracks: Int
    public let measuredCount: Int
    public let provisionalCount: Int
    public let staleCount: Int
    public let unmappedCount: Int

    public var mappedCount: Int { measuredCount + provisionalCount }

    public init(
        totalTracks: Int,
        measuredCount: Int,
        provisionalCount: Int,
        staleCount: Int,
        unmappedCount: Int
    ) {
        self.totalTracks = totalTracks
        self.measuredCount = measuredCount
        self.provisionalCount = provisionalCount
        self.staleCount = staleCount
        self.unmappedCount = unmappedCount
    }
}

/// Iso-density contour line set in unit field space `[0, 1] x [0, 1]`.
public struct SoundMapContour: Codable, Sendable, Equatable, Hashable {
    public let level: Double
    public let isIndexContour: Bool
    /// Chained polylines in unit field space `[0, 1] x [0, 1]`.
    public let polylines: [[SIMD2<Float>]]
    public let segmentCount: Int

    public init(
        level: Double,
        isIndexContour: Bool,
        polylines: [[SIMD2<Float>]],
        segmentCount: Int
    ) {
        self.level = level
        self.isIndexContour = isIndexContour
        self.polylines = polylines
        self.segmentCount = segmentCount
    }
}

/// Built Sound Map field containing locked basis, canonical UUID-ordered rows, unit-space positions,
/// 128×128 density grid, packed CSR spatial index, and marching-squares relief contours.
public struct SoundMap: Sendable, Equatable {
    public static let defaultGridDimension: Int = 128

    public let basis: MapBasis
    public let rows: [MapRow]
    public let positions: [SIMD2<Float>]
    public let coverage: SoundMapCoverage
    public let gridDimension: Int
    public let cellCounts: [Int]
    public let smoothedDensity: [Float]
    /// Packed CSR offsets of length `gridDimension * gridDimension + 1` into `cellRowIndices`.
    public let cellOffsets: [Int]
    /// Packed row indices grouped by cell in canonical UUID byte order.
    public let cellRowIndices: [Int]
    public let contours: [SoundMapContour]
    public let peakCellIndex: Int?
    public let peakCellCount: Int

    public init(
        basis: MapBasis,
        rows: [MapRow],
        positions: [SIMD2<Float>],
        coverage: SoundMapCoverage,
        gridDimension: Int = SoundMap.defaultGridDimension,
        cellCounts: [Int],
        smoothedDensity: [Float],
        cellOffsets: [Int],
        cellRowIndices: [Int],
        contours: [SoundMapContour],
        peakCellIndex: Int?,
        peakCellCount: Int
    ) {
        self.basis = basis
        self.rows = rows
        self.positions = positions
        self.coverage = coverage
        self.gridDimension = gridDimension
        self.cellCounts = cellCounts
        self.smoothedDensity = smoothedDensity
        self.cellOffsets = cellOffsets
        self.cellRowIndices = cellRowIndices
        self.contours = contours
        self.peakCellIndex = peakCellIndex
        self.peakCellCount = peakCellCount
    }

    /// O(log n) lookup of a track's index in `rows` / `positions` using UUID byte-order binary search.
    public func rowIndex(for trackID: UUID) -> Int? {
        var lo = 0
        var hi = rows.count - 1
        while lo <= hi {
            let mid = lo + (hi - lo) / 2
            let cmp = compareUUIDBytes(rows[mid].trackID, trackID)
            if cmp == 0 {
                return mid
            } else if cmp < 0 {
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return nil
    }

    /// Maps a unit-space point in `[0, 1]^2` to clamped grid coordinates `(0..<gridDimension)`.
    public func cellCoordinates(for point: SIMD2<Float>) -> (x: Int, y: Int) {
        let g = gridDimension
        guard g > 0 else { return (0, 0) }
        let fx = point.x.isFinite ? Double(point.x) : 0.5
        let fy = point.y.isFinite ? Double(point.y) : 0.5
        let cx = max(0, min(g - 1, Int(floor(fx * Double(g)))))
        let cy = max(0, min(g - 1, Int(floor(fy * Double(g)))))
        return (cx, cy)
    }

    /// Returns the packed slice of row indices belonging to cell `(cx, cy)`.
    public func rowIndices(inCellX cx: Int, cellY cy: Int) -> ArraySlice<Int> {
        guard cx >= 0, cx < gridDimension, cy >= 0, cy < gridDimension else {
            return ArraySlice<Int>()
        }
        let cell = cy * gridDimension + cx
        guard cell + 1 < cellOffsets.count else { return ArraySlice<Int>() }
        return cellRowIndices[cellOffsets[cell]..<cellOffsets[cell + 1]]
    }
}

/// Typed failures thrown by `SoundMapBuilder`.
public enum SoundMapError: Error, LocalizedError, Sendable, Equatable {
    case noCoverage
    case invalidBasis

    public var errorDescription: String? {
        switch self {
        case .noCoverage:
            return String(localized: "No measured or provisional tracks are available to project onto the Sound Map.")
        case .invalidBasis:
            return String(localized: "The supplied Sound Map basis does not match the 29-column feature schema.")
        }
    }
}

/// Pure, deterministic Sound Map projection, density grid, spatial index, and contour builder.
public enum SoundMapBuilder: Sendable {
    public static let totalFeatureColumns: Int = 29
    public static let gridDimension: Int = 128
    public static let minimumObservationFraction: Double = 0.20
    public static let minimumColumnStdDev: Double = 1e-6
    public static let zScoreClipLimit: Double = 3.0
    public static let brightnessLabelCorrelationThreshold: Double = 0.55
    public static let keyConfidenceThreshold: Double = 0.60
    public static let bpmConfidenceThreshold: Double = 0.60
    private static let fieldMargin: Double = 0.04

    // Group weights per Section 3.I.4: 0.35 timbre, 0.35 shape, 0.15 DR/tilt, 0.10 tempo, 0.05 key.
    private static let groupWeights: [Double] = [0.35, 0.35, 0.15, 0.10, 0.05]

    private static func groupIndex(forFeatureColumn col: Int) -> Int {
        switch col {
        case 0...11: return 0
        case 12...22: return 1
        case 23...24: return 2
        case 25: return 3
        default: return 4
        }
    }

    private static func featureName(forColumn col: Int, useLogCentroid: Bool) -> String {
        switch col {
        case 0...11: return "MFCC \(col + 1)"
        case 12: return useLogCentroid ? "Spectral Centroid (log Hz)" : "Spectral Centroid"
        case 13: return "Spectral Rolloff"
        case 14: return "Spectral Flatness"
        case 15: return "Zero-Crossing Rate"
        case 16: return "Crest Proxy"
        case 17: return "Bass Ratio"
        case 18: return "Low-Mid Ratio"
        case 19: return "High-Mid Ratio"
        case 20: return "Treble Ratio"
        case 21: return "Spectral Flux"
        case 22: return "RMS Energy"
        case 23: return "Dynamic Range (DR)"
        case 24: return "Spectral Tilt (dB/oct)"
        case 25: return "Tempo (log2 BPM)"
        case 26: return "Key Wheel Cos"
        case 27: return "Key Wheel Sin"
        case 28: return "Key Mode"
        default: return "Feature \(col)"
        }
    }

    /// Builds a deterministic `SoundMap` using weighted PCA over up to 29 acoustic & harmonic features,
    /// Accelerate BLAS/LAPACK eigensolve, deterministic sign & repeated-eigenspace resolution,
    /// 128² `[1,4,6,4,1]/16` smoothed density, packed CSR cell index, and marching-squares contours.
    public static func build(_ rows: [MapRow], basis lockedBasis: MapBasis? = nil) throws -> SoundMap {
        let (mappedRows, coverage) = prepareAndDeduplicateRows(rows)
        guard !mappedRows.isEmpty else {
            throw SoundMapError.noCoverage
        }

        if let locked = lockedBasis {
            guard isBasisValid(locked) else {
                throw SoundMapError.invalidBasis
            }
            if locked.isLiteralBrightnessEnergy {
                return buildProjectedMap(
                    mappedRows: mappedRows,
                    coverage: coverage,
                    basis: locked,
                    rawProjected: extractLiteralBrightnessEnergy(mappedRows)
                )
            }
            let rawProjected = projectWithLockedBasis(mappedRows, basis: locked)
            return buildProjectedMap(
                mappedRows: mappedRows,
                coverage: coverage,
                basis: locked,
                rawProjected: rawProjected
            )
        }

        let n = mappedRows.count
        let useLogCentroid = mappedRows.allSatisfy { row in
            guard let hz = row.centroidHz else { return false }
            return hz.isFinite && hz > 0.0
        }

        // Extract raw 29-column feature matrix with explicit presence masks.
        var rawValues = [Double](repeating: 0.0, count: n * totalFeatureColumns)
        var presentMask = [Bool](repeating: false, count: n * totalFeatureColumns)
        var brightnessSignal = [Double](repeating: 0.0, count: n)
        var energySignal = [Double](repeating: 0.0, count: n)

        for i in 0..<n {
            let row = mappedRows[i]
            let vec = row.vector!.values
            let base = i * totalFeatureColumns

            for c in 0..<12 {
                let v = Double(vec[c])
                rawValues[base + c] = v
                presentMask[base + c] = true
            }

            if useLogCentroid, let hz = row.centroidHz {
                let logHz = log2(hz)
                rawValues[base + 12] = logHz
                presentMask[base + 12] = true
                brightnessSignal[i] = logHz
            } else {
                let v12 = Double(vec[12])
                rawValues[base + 12] = v12
                presentMask[base + 12] = true
                brightnessSignal[i] = v12
            }

            for c in 13...22 {
                let v = Double(vec[c])
                rawValues[base + c] = v
                presentMask[base + c] = true
            }
            energySignal[i] = Double(vec[22])

            if let dr = row.dynamicRangeDR, dr.isFinite, dr > 0.0 {
                rawValues[base + 23] = dr
                presentMask[base + 23] = true
            }
            if let tilt = row.tiltDBPerOctave, tilt.isFinite {
                rawValues[base + 24] = tilt
                presentMask[base + 24] = true
            }
            if let bpm = row.harmonicProfile.bpm,
               bpm.isFinite, bpm > 0.0,
               row.harmonicProfile.bpmConfidence >= bpmConfidenceThreshold {
                rawValues[base + 25] = log2(bpm)
                presentMask[base + 25] = true
            }
            if let key = row.harmonicProfile.key,
               row.harmonicProfile.keyConfidence >= keyConfidenceThreshold {
                let theta = (2.0 * Double.pi * Double(key.camelotNumber - 1)) / 12.0
                rawValues[base + 26] = cos(theta)
                rawValues[base + 27] = sin(theta)
                rawValues[base + 28] = key.isMajor ? 1.0 : -1.0
                presentMask[base + 26] = true
                presentMask[base + 27] = true
                presentMask[base + 28] = true
            }
        }

        // Column filtering: require >= 20% observations and sigma >= 1e-6.
        let minObsCount = max(2, Int(ceil(minimumObservationFraction * Double(n))))
        var activeColumns: [Int] = []
        var colMeans: [Double] = []
        var colStdDevs: [Double] = []
        var activeCountPerGroup = [Int](repeating: 0, count: groupWeights.count)

        if n >= 2 {
            for c in 0..<totalFeatureColumns {
                var obsCount = 0
                var sum = 0.0
                for i in 0..<n {
                    if presentMask[i * totalFeatureColumns + c] {
                        sum += rawValues[i * totalFeatureColumns + c]
                        obsCount += 1
                    }
                }
                guard obsCount >= minObsCount else { continue }
                let mean = sum / Double(obsCount)
                var sqSum = 0.0
                for i in 0..<n {
                    if presentMask[i * totalFeatureColumns + c] {
                        let dVal = rawValues[i * totalFeatureColumns + c] - mean
                        sqSum += dVal * dVal
                    }
                }
                let variance = sqSum / Double(max(1, obsCount - 1))
                let sigma = sqrt(max(0.0, variance))
                guard sigma.isFinite, sigma >= minimumColumnStdDev else { continue }

                activeColumns.append(c)
                colMeans.append(mean)
                colStdDevs.append(sigma)
                activeCountPerGroup[groupIndex(forFeatureColumn: c)] += 1
            }
        }

        let d = activeColumns.count

        // Degenerate zero-variance / single-track stack: never spread identical rows into an artificial cloud.
        if n < 2 || d == 0 {
            let zeroAxisX = SoundMapAxisDescriptor(
                label: "PC1",
                varianceRetained: 0.0,
                brightnessCorrelation: 0.0,
                energyCorrelation: 0.0,
                dominantLoadings: []
            )
            let zeroAxisY = SoundMapAxisDescriptor(
                label: "PC2",
                varianceRetained: 0.0,
                brightnessCorrelation: 0.0,
                energyCorrelation: 0.0,
                dominantLoadings: []
            )
            let basis = MapBasis(
                activeColumns: [],
                columnMeans: [],
                columnStdDevs: [],
                standardizedRecenterMeans: [],
                columnWeights: [],
                useLogCentroidColumn: useLogCentroid,
                pc1Vector: [],
                pc2Vector: [],
                rank: 0,
                origin: SIMD2<Float>(0.0, 0.0),
                scale: 0.0,
                totalVarianceRetained: 0.0,
                xAxis: zeroAxisX,
                yAxis: zeroAxisY,
                isLiteralBrightnessEnergy: false
            )
            return buildProjectedMap(
                mappedRows: mappedRows,
                coverage: coverage,
                basis: basis,
                rawProjected: [Double](repeating: 0.0, count: n * 2)
            )
        }

        // Reallocate empty groups proportionally and compute √(groupWeight / activeColumnsInGroup).
        var totalActiveGroupWeight = 0.0
        for g in 0..<groupWeights.count where activeCountPerGroup[g] > 0 {
            totalActiveGroupWeight += groupWeights[g]
        }
        var colWeights = [Double](repeating: 1.0, count: d)
        for j in 0..<d {
            let g = groupIndex(forFeatureColumn: activeColumns[j])
            let effectiveGroupWeight = groupWeights[g] / max(1e-12, totalActiveGroupWeight)
            colWeights[j] = sqrt(effectiveGroupWeight / Double(activeCountPerGroup[g]))
        }

        // Standardize, clip z to ±3, impute missing at 0 (observed mean), re-center, and weight.
        var xMatrix = [Double](repeating: 0.0, count: n * d)
        var recenterMeans = [Double](repeating: 0.0, count: d)

        for j in 0..<d {
            let col = activeColumns[j]
            let mean = colMeans[j]
            let invSigma = 1.0 / colStdDevs[j]
            var zSum = 0.0
            for i in 0..<n {
                let rawIdx = i * totalFeatureColumns + col
                let z: Double
                if presentMask[rawIdx] {
                    let rawZ = (rawValues[rawIdx] - mean) * invSigma
                    z = min(zScoreClipLimit, max(-zScoreClipLimit, rawZ))
                } else {
                    z = 0.0
                }
                xMatrix[i * d + j] = z
                zSum += z
            }
            let recenter = zSum / Double(n)
            recenterMeans[j] = recenter
            let weight = colWeights[j]
            for i in 0..<n {
                xMatrix[i * d + j] = (xMatrix[i * d + j] - recenter) * weight
            }
        }

        // Covariance C = (X^T X) / (n - 1) via Accelerate BLAS.
        var cov = [Double](repeating: 0.0, count: d * d)
        xMatrix.withUnsafeBufferPointer { xBuf in
            cov.withUnsafeMutableBufferPointer { cBuf in
                guard let xPtr = xBuf.baseAddress, let cPtr = cBuf.baseAddress else { return }
                cblas_dgemm(
                    CblasRowMajor,
                    CblasTrans,
                    CblasNoTrans,
                    Int32(d),
                    Int32(d),
                    Int32(n),
                    1.0 / Double(n - 1),
                    xPtr,
                    Int32(d),
                    xPtr,
                    Int32(d),
                    0.0,
                    cPtr,
                    Int32(d)
                )
            }
        }
        // Symmetrize exactly to eliminate sub-ULP rounding asymmetry.
        for r in 0..<d {
            for c in (r + 1)..<d {
                let avg = 0.5 * (cov[r * d + c] + cov[c * d + r])
                cov[r * d + c] = avg
                cov[c * d + r] = avg
            }
        }

        // Symmetric eigensolve via Accelerate LAPACK `dsyev_`.
        var jobz = CChar(UInt8(ascii: "V"))
        var uplo = CChar(UInt8(ascii: "U"))
        var nCLPK = __CLPK_integer(d)
        var lda = __CLPK_integer(d)
        var lwork = __CLPK_integer(-1)
        var workQuery: Double = 0.0
        var info: __CLPK_integer = 0
        var eigenvalues = [Double](repeating: 0.0, count: d)
        var eigenMatrix = cov

        dsyev_(&jobz, &uplo, &nCLPK, &eigenMatrix, &lda, &eigenvalues, &workQuery, &lwork, &info)
        let optimalWork = max(1, Int(workQuery.rounded(.up)))
        var work = [Double](repeating: 0.0, count: optimalWork)
        lwork = __CLPK_integer(optimalWork)
        dsyev_(&jobz, &uplo, &nCLPK, &eigenMatrix, &lda, &eigenvalues, &work, &lwork, &info)

        // Extract descending eigenvalues and eigenvectors (column j is `eigenMatrix[j*d..<(j+1)*d]`).
        var descValues: [Double] = []
        var descVectors: [[Double]] = []
        descValues.reserveCapacity(d)
        descVectors.reserveCapacity(d)
        if info == 0 {
            for idx in stride(from: d - 1, through: 0, by: -1) {
                descValues.append(max(0.0, eigenvalues[idx]))
                let start = idx * d
                descVectors.append(Array(eigenMatrix[start..<(start + d)]))
            }
        } else {
            // Defensive fallback if LAPACK reports non-convergence.
            for idx in 0..<d {
                var e = [Double](repeating: 0.0, count: d)
                e[idx] = 1.0
                descValues.append(0.0)
                descVectors.append(e)
            }
        }

        // Deterministic canonical Gram-Schmidt inside any repeated eigenspace.
        canonicalizeRepeatedEigenspaces(eigenvalues: descValues, eigenvectors: &descVectors, dimension: d)

        let totalVariance = descValues.reduce(0.0, +)
        let lambda1 = descValues[0]
        let lambda2 = d >= 2 ? descValues[1] : 0.0

        let rank: Int
        var pc1 = [Double](repeating: 0.0, count: d)
        var pc2 = [Double](repeating: 0.0, count: d)

        if totalVariance <= 1e-12 || lambda1 <= 1e-12 {
            rank = 0
        } else if n < 3 || d < 2 || lambda2 <= 1e-12 * max(1.0, lambda1) {
            rank = 1
            pc1 = descVectors[0]
        } else {
            rank = 2
            pc1 = descVectors[0]
            pc2 = descVectors[1]
        }

        // Resolve deterministic eigenvector signs (brightness -> energy -> largest abs loading, smallest index tie).
        var rBright1 = 0.0
        var rEnergy1 = 0.0
        if rank >= 1 {
            (pc1, rBright1, rEnergy1) = resolveComponentSign(
                vector: pc1,
                xMatrix: xMatrix,
                rowCount: n,
                dim: d,
                brightnessSignal: brightnessSignal,
                energySignal: energySignal
            )
        }
        var rBright2 = 0.0
        var rEnergy2 = 0.0
        if rank >= 2 {
            (pc2, rBright2, rEnergy2) = resolveComponentSign(
                vector: pc2,
                xMatrix: xMatrix,
                rowCount: n,
                dim: d,
                brightnessSignal: brightnessSignal,
                energySignal: energySignal
            )
        }

        // Project `P = X * V_2` via Accelerate BLAS (`cblas_dgemm`).
        var vMatrix = [Double](repeating: 0.0, count: d * 2)
        for j in 0..<d {
            vMatrix[j * 2] = pc1[j]
            vMatrix[j * 2 + 1] = pc2[j]
        }
        var rawProjected = [Double](repeating: 0.0, count: n * 2)
        xMatrix.withUnsafeBufferPointer { xBuf in
            vMatrix.withUnsafeBufferPointer { vBuf in
                rawProjected.withUnsafeMutableBufferPointer { pBuf in
                    guard let xPtr = xBuf.baseAddress,
                          let vPtr = vBuf.baseAddress,
                          let pPtr = pBuf.baseAddress else { return }
                    cblas_dgemm(
                        CblasRowMajor,
                        CblasNoTrans,
                        CblasNoTrans,
                        Int32(n),
                        Int32(2),
                        Int32(d),
                        1.0,
                        xPtr,
                        Int32(d),
                        vPtr,
                        Int32(2),
                        0.0,
                        pPtr,
                        Int32(2)
                    )
                }
            }
        }

        let (origin, scale) = fitSquareOriginAndScale(rawProjected: rawProjected, count: n)

        let varRet1 = totalVariance > 1e-12 && rank >= 1 ? (lambda1 / totalVariance) : 0.0
        let varRet2 = totalVariance > 1e-12 && rank >= 2 ? (lambda2 / totalVariance) : 0.0

        let xLabel = abs(rBright1) >= brightnessLabelCorrelationThreshold ? "brighter →" : "PC1"
        let yLabel = abs(rBright2) >= brightnessLabelCorrelationThreshold ? "brighter ↑" : "PC2"

        let xAxis = SoundMapAxisDescriptor(
            label: xLabel,
            varianceRetained: varRet1,
            brightnessCorrelation: rBright1,
            energyCorrelation: rEnergy1,
            dominantLoadings: dominantLoadings(for: pc1, activeColumns: activeColumns, useLogCentroid: useLogCentroid)
        )
        let yAxis = SoundMapAxisDescriptor(
            label: yLabel,
            varianceRetained: varRet2,
            brightnessCorrelation: rBright2,
            energyCorrelation: rEnergy2,
            dominantLoadings: dominantLoadings(for: pc2, activeColumns: activeColumns, useLogCentroid: useLogCentroid)
        )

        let basis = MapBasis(
            activeColumns: activeColumns,
            columnMeans: colMeans,
            columnStdDevs: colStdDevs,
            standardizedRecenterMeans: recenterMeans,
            columnWeights: colWeights,
            useLogCentroidColumn: useLogCentroid,
            pc1Vector: pc1,
            pc2Vector: pc2,
            rank: rank,
            origin: origin,
            scale: scale,
            totalVarianceRetained: min(1.0, varRet1 + varRet2),
            xAxis: xAxis,
            yAxis: yAxis,
            isLiteralBrightnessEnergy: false
        )

        return buildProjectedMap(
            mappedRows: mappedRows,
            coverage: coverage,
            basis: basis,
            rawProjected: rawProjected
        )
    }

    /// Literal Brightness × Energy proxy mode (Section 3.I.4) using `vector[12]` and `vector[22]`.
    public static func buildLiteralBrightnessEnergy(_ rows: [MapRow]) throws -> SoundMap {
        let (mappedRows, coverage) = prepareAndDeduplicateRows(rows)
        guard !mappedRows.isEmpty else {
            throw SoundMapError.noCoverage
        }
        let rawProjected = extractLiteralBrightnessEnergy(mappedRows)
        let (origin, scale) = fitSquareOriginAndScale(rawProjected: rawProjected, count: mappedRows.count)

        let basis = MapBasis(
            activeColumns: [12, 22],
            columnMeans: [0.0, 0.0],
            columnStdDevs: [1.0, 1.0],
            standardizedRecenterMeans: [0.0, 0.0],
            columnWeights: [1.0, 1.0],
            useLogCentroidColumn: false,
            pc1Vector: [1.0, 0.0],
            pc2Vector: [0.0, 1.0],
            rank: scale > 0 ? 2 : 0,
            origin: origin,
            scale: scale,
            totalVarianceRetained: 1.0,
            xAxis: SoundMapAxisDescriptor(
                label: "Brightness",
                varianceRetained: 0.5,
                brightnessCorrelation: 1.0,
                energyCorrelation: 0.0,
                dominantLoadings: [MapFeatureLoading(featureIndex: 12, featureName: "Spectral Centroid", loading: 1.0)]
            ),
            yAxis: SoundMapAxisDescriptor(
                label: "Energy",
                varianceRetained: 0.5,
                brightnessCorrelation: 0.0,
                energyCorrelation: 1.0,
                dominantLoadings: [MapFeatureLoading(featureIndex: 22, featureName: "RMS Energy", loading: 1.0)]
            ),
            isLiteralBrightnessEnergy: true
        )

        return buildProjectedMap(
            mappedRows: mappedRows,
            coverage: coverage,
            basis: basis,
            rawProjected: rawProjected
        )
    }

    // MARK: - Row Preparation & Deduplication

    private static func prepareAndDeduplicateRows(_ rows: [MapRow]) -> ([MapRow], SoundMapCoverage) {
        // Deduplicate exact duplicate track IDs deterministically:
        // prefer `.measured` > `.provisional` > `.stale` > `.unmapped`, then first occurrence.
        func provenanceRank(_ p: MapRowProvenance) -> Int {
            switch p {
            case .measured: return 3
            case .provisional: return 2
            case .stale: return 1
            case .unmapped: return 0
            }
        }

        var byID: [UUID: MapRow] = [:]
        byID.reserveCapacity(rows.count)
        for row in rows {
            if let existing = byID[row.trackID] {
                let newScore = (row.hasValidVector ? 10 : 0) + provenanceRank(row.provenance)
                let oldScore = (existing.hasValidVector ? 10 : 0) + provenanceRank(existing.provenance)
                if newScore > oldScore {
                    byID[row.trackID] = row
                }
            } else {
                byID[row.trackID] = row
            }
        }

        let uniqueRows = Array(byID.values)
        var measuredCount = 0
        var provisionalCount = 0
        var staleCount = 0
        var unmappedCount = 0
        var mappedRows: [MapRow] = []
        mappedRows.reserveCapacity(uniqueRows.count)

        for row in uniqueRows {
            switch row.provenance {
            case .stale:
                staleCount += 1
            case .unmapped:
                unmappedCount += 1
            case .measured:
                if row.hasValidVector {
                    measuredCount += 1
                    mappedRows.append(row)
                } else {
                    unmappedCount += 1
                }
            case .provisional:
                if row.hasValidVector {
                    provisionalCount += 1
                    mappedRows.append(row)
                } else {
                    unmappedCount += 1
                }
            }
        }

        // Canonical UUID byte order.
        mappedRows.sort { compareUUIDBytes($0.trackID, $1.trackID) < 0 }

        let coverage = SoundMapCoverage(
            totalTracks: uniqueRows.count,
            measuredCount: measuredCount,
            provisionalCount: provisionalCount,
            staleCount: staleCount,
            unmappedCount: unmappedCount
        )
        return (mappedRows, coverage)
    }

    // MARK: - Locked Basis Validation & Projection

    private static func isBasisValid(_ basis: MapBasis) -> Bool {
        let d = basis.activeColumns.count
        guard basis.columnMeans.count == d,
              basis.columnStdDevs.count == d,
              basis.standardizedRecenterMeans.count == d,
              basis.columnWeights.count == d,
              basis.pc1Vector.count == d,
              basis.pc2Vector.count == d,
              basis.origin.x.isFinite,
              basis.origin.y.isFinite,
              basis.scale.isFinite,
              basis.scale >= 0.0 else {
            return false
        }
        for col in basis.activeColumns {
            guard (0..<totalFeatureColumns).contains(col) else { return false }
        }
        for sigma in basis.columnStdDevs {
            guard sigma.isFinite, sigma > 0.0 else { return false }
        }
        return true
    }

    private static func extractLiteralBrightnessEnergy(_ rows: [MapRow]) -> [Double] {
        var out = [Double](repeating: 0.0, count: rows.count * 2)
        for i in 0..<rows.count {
            let row = rows[i]
            let vec = row.vector!.values
            out[i * 2] = row.brightnessProxy ?? Double(vec[12])
            out[i * 2 + 1] = row.energyProxy ?? Double(vec[22])
        }
        return out
    }

    private static func projectWithLockedBasis(_ rows: [MapRow], basis: MapBasis) -> [Double] {
        let n = rows.count
        let d = basis.activeColumns.count
        guard d > 0 else {
            return [Double](repeating: 0.0, count: n * 2)
        }
        var xMatrix = [Double](repeating: 0.0, count: n * d)
        for i in 0..<n {
            let row = rows[i]
            let vec = row.vector!.values
            for j in 0..<d {
                let col = basis.activeColumns[j]
                let value: Double?
                switch col {
                case 0...11:
                    value = Double(vec[col])
                case 12:
                    if basis.useLogCentroidColumn, let hz = row.centroidHz, hz.isFinite, hz > 0.0 {
                        value = log2(hz)
                    } else if basis.useLogCentroidColumn {
                        value = nil
                    } else {
                        value = Double(vec[12])
                    }
                case 13...22:
                    value = Double(vec[col])
                case 23:
                    value = row.dynamicRangeDR
                case 24:
                    value = row.tiltDBPerOctave
                case 25:
                    if let bpm = row.harmonicProfile.bpm, bpm.isFinite, bpm > 0.0,
                       row.harmonicProfile.bpmConfidence >= bpmConfidenceThreshold {
                        value = log2(bpm)
                    } else {
                        value = nil
                    }
                case 26:
                    if let key = row.harmonicProfile.key, row.harmonicProfile.keyConfidence >= keyConfidenceThreshold {
                        let theta = (2.0 * Double.pi * Double(key.camelotNumber - 1)) / 12.0
                        value = cos(theta)
                    } else {
                        value = nil
                    }
                case 27:
                    if let key = row.harmonicProfile.key, row.harmonicProfile.keyConfidence >= keyConfidenceThreshold {
                        let theta = (2.0 * Double.pi * Double(key.camelotNumber - 1)) / 12.0
                        value = sin(theta)
                    } else {
                        value = nil
                    }
                case 28:
                    if let key = row.harmonicProfile.key, row.harmonicProfile.keyConfidence >= keyConfidenceThreshold {
                        value = key.isMajor ? 1.0 : -1.0
                    } else {
                        value = nil
                    }
                default:
                    value = nil
                }

                let z: Double
                if let value, value.isFinite {
                    let rawZ = (value - basis.columnMeans[j]) / basis.columnStdDevs[j]
                    z = min(zScoreClipLimit, max(-zScoreClipLimit, rawZ))
                } else {
                    z = 0.0
                }
                xMatrix[i * d + j] = (z - basis.standardizedRecenterMeans[j]) * basis.columnWeights[j]
            }
        }

        var vMatrix = [Double](repeating: 0.0, count: d * 2)
        for j in 0..<d {
            vMatrix[j * 2] = basis.pc1Vector[j]
            vMatrix[j * 2 + 1] = basis.pc2Vector[j]
        }
        var rawProjected = [Double](repeating: 0.0, count: n * 2)
        xMatrix.withUnsafeBufferPointer { xBuf in
            vMatrix.withUnsafeBufferPointer { vBuf in
                rawProjected.withUnsafeMutableBufferPointer { pBuf in
                    guard let xPtr = xBuf.baseAddress,
                          let vPtr = vBuf.baseAddress,
                          let pPtr = pBuf.baseAddress else { return }
                    cblas_dgemm(
                        CblasRowMajor,
                        CblasNoTrans,
                        CblasNoTrans,
                        Int32(n),
                        Int32(2),
                        Int32(d),
                        1.0,
                        xPtr,
                        Int32(d),
                        vPtr,
                        Int32(2),
                        0.0,
                        pPtr,
                        Int32(2)
                    )
                }
            }
        }
        return rawProjected
    }

    // MARK: - Deterministic Repeated Eigenspaces & Sign Resolution

    private static func canonicalizeRepeatedEigenspaces(
        eigenvalues: [Double],
        eigenvectors: inout [[Double]],
        dimension d: Int
    ) {
        guard d >= 2 else { return }
        let topScale = max(1.0, eigenvalues[0])
        let tol = 1e-7 * topScale

        var start = 0
        while start < d {
            var end = start + 1
            while end < d && abs(eigenvalues[end] - eigenvalues[start]) <= tol {
                end += 1
            }
            let multiplicity = end - start
            // Only canonicalize clusters touching the first two principal components.
            if multiplicity >= 2 && start < 2 {
                let clusterBasis = Array(eigenvectors[start..<end])
                var canonical: [[Double]] = []
                canonical.reserveCapacity(multiplicity)

                for col in 0..<d where canonical.count < multiplicity {
                    // Project canonical basis vector e_col onto span(clusterBasis).
                    var projected = [Double](repeating: 0.0, count: d)
                    for u in clusterBasis {
                        let coeff = u[col]
                        if coeff != 0.0 {
                            for i in 0..<d {
                                projected[i] += coeff * u[i]
                            }
                        }
                    }
                    // Two-pass modified Gram-Schmidt against already accepted vectors.
                    for _ in 0..<2 {
                        for q in canonical {
                            var dot = 0.0
                            for i in 0..<d { dot += projected[i] * q[i] }
                            for i in 0..<d { projected[i] -= dot * q[i] }
                        }
                    }
                    var normSq = 0.0
                    for i in 0..<d { normSq += projected[i] * projected[i] }
                    if normSq > 1e-18 {
                        let invNorm = 1.0 / sqrt(normSq)
                        for i in 0..<d { projected[i] *= invNorm }
                        canonical.append(projected)
                    }
                }

                if canonical.count == multiplicity {
                    for offset in 0..<multiplicity {
                        eigenvectors[start + offset] = canonical[offset]
                    }
                }
            }
            start = end
        }
    }

    private static func resolveComponentSign(
        vector: [Double],
        xMatrix: [Double],
        rowCount n: Int,
        dim d: Int,
        brightnessSignal: [Double],
        energySignal: [Double]
    ) -> (vector: [Double], brightnessCorrelation: Double, energyCorrelation: Double) {
        var scores = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            var acc = 0.0
            let rowBase = i * d
            for j in 0..<d {
                acc += xMatrix[rowBase + j] * vector[j]
            }
            scores[i] = acc
        }

        var rBright = pearsonCorrelation(scores, brightnessSignal)
        var rEnergy = pearsonCorrelation(scores, energySignal)

        var shouldFlip = false
        if abs(rBright) > 1e-6 {
            shouldFlip = rBright < 0.0
        } else if abs(rEnergy) > 1e-6 {
            shouldFlip = rEnergy < 0.0
        } else {
            var bestIdx = 0
            var bestAbs = -1.0
            for j in 0..<d {
                let mag = abs(vector[j])
                if mag > bestAbs + 1e-12 {
                    bestAbs = mag
                    bestIdx = j
                }
            }
            shouldFlip = vector[bestIdx] < 0.0
        }

        if shouldFlip {
            let flipped = vector.map { -$0 }
            rBright = -rBright
            rEnergy = -rEnergy
            return (flipped, rBright, rEnergy)
        }
        return (vector, rBright, rEnergy)
    }

    private static func pearsonCorrelation(_ xs: [Double], _ ys: [Double]) -> Double {
        let n = min(xs.count, ys.count)
        guard n >= 2 else { return 0.0 }
        let meanX = xs.reduce(0.0, +) / Double(n)
        let meanY = ys.reduce(0.0, +) / Double(n)
        var num = 0.0
        var denX = 0.0
        var denY = 0.0
        for i in 0..<n {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            num += dx * dy
            denX += dx * dx
            denY += dy * dy
        }
        let denom = sqrt(denX * denY)
        guard denom > 1e-12 else { return 0.0 }
        return max(-1.0, min(1.0, num / denom))
    }

    private static func dominantLoadings(
        for vector: [Double],
        activeColumns: [Int],
        useLogCentroid: Bool
    ) -> [MapFeatureLoading] {
        guard vector.count == activeColumns.count, !vector.isEmpty else { return [] }
        let indexed = (0..<vector.count).map { j in
            MapFeatureLoading(
                featureIndex: activeColumns[j],
                featureName: featureName(forColumn: activeColumns[j], useLogCentroid: useLogCentroid),
                loading: vector[j]
            )
        }
        return indexed
            .sorted { lhs, rhs in
                let absL = abs(lhs.loading)
                let absR = abs(rhs.loading)
                if abs(absL - absR) > 1e-12 { return absL > absR }
                return lhs.featureIndex < rhs.featureIndex
            }
            .prefix(4)
            .map { $0 }
    }

    // MARK: - Square-Pixel Fit, 128² Density Grid, CSR Spatial Index & Marching Squares

    private static func fitSquareOriginAndScale(rawProjected: [Double], count n: Int) -> (SIMD2<Float>, Float) {
        guard n > 0 else { return (SIMD2<Float>(0, 0), 0) }
        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for i in 0..<n {
            let x = rawProjected[i * 2]
            let y = rawProjected[i * 2 + 1]
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
        let cx = 0.5 * (minX + maxX)
        let cy = 0.5 * (minY + maxY)
        let span = max(maxX - minX, maxY - minY)
        let usableSpan = 1.0 - 2.0 * fieldMargin
        let scale: Float = span > 1e-12 ? Float(usableSpan / span) : 0.0
        return (SIMD2<Float>(Float(cx), Float(cy)), scale)
    }

    private static func buildProjectedMap(
        mappedRows: [MapRow],
        coverage: SoundMapCoverage,
        basis: MapBasis,
        rawProjected: [Double]
    ) -> SoundMap {
        let n = mappedRows.count
        let g = gridDimension
        let cellTotal = g * g

        var positions = [SIMD2<Float>](repeating: SIMD2<Float>(0.5, 0.5), count: n)
        var cellCounts = [Int](repeating: 0, count: cellTotal)
        var rowCells = [Int](repeating: 0, count: n)

        let ox = Double(basis.origin.x)
        let oy = Double(basis.origin.y)
        let sc = Double(basis.scale)

        for i in 0..<n {
            let px = 0.5 + (rawProjected[i * 2] - ox) * sc
            let py = 0.5 + (rawProjected[i * 2 + 1] - oy) * sc
            let pos = SIMD2<Float>(Float(px), Float(py))
            positions[i] = pos

            let cx = max(0, min(g - 1, Int(floor(px * Double(g)))))
            let cy = max(0, min(g - 1, Int(floor(py * Double(g)))))
            let cell = cy * g + cx
            rowCells[i] = cell
            cellCounts[cell] += 1
        }

        // Packed CSR cell -> row index in one linear counting pass.
        var cellOffsets = [Int](repeating: 0, count: cellTotal + 1)
        var running = 0
        var peakCell: Int?
        var peakCount = 0
        for c in 0..<cellTotal {
            cellOffsets[c] = running
            let cnt = cellCounts[c]
            running += cnt
            if cnt > peakCount {
                peakCount = cnt
                peakCell = c
            }
        }
        cellOffsets[cellTotal] = running

        var writeCursor = Array(cellOffsets.prefix(cellTotal))
        var cellRowIndices = [Int](repeating: 0, count: n)
        for i in 0..<n {
            let cell = rowCells[i]
            cellRowIndices[writeCursor[cell]] = i
            writeCursor[cell] += 1
        }

        let smoothed = separableDensityBlur(cellCounts: cellCounts, dimension: g)
        let contours = extractContours(smoothedDensity: smoothed, dimension: g)

        return SoundMap(
            basis: basis,
            rows: mappedRows,
            positions: positions,
            coverage: coverage,
            gridDimension: g,
            cellCounts: cellCounts,
            smoothedDensity: smoothed,
            cellOffsets: cellOffsets,
            cellRowIndices: cellRowIndices,
            contours: contours,
            peakCellIndex: peakCell,
            peakCellCount: peakCount
        )
    }

    /// Separable normalized `[1, 4, 6, 4, 1] / 16` 2D blur over the 128×128 cell count grid.
    internal static func separableDensityBlur(cellCounts: [Int], dimension g: Int) -> [Float] {
        let total = g * g
        var temp = [Float](repeating: 0.0, count: total)
        var out = [Float](repeating: 0.0, count: total)
        let k0: Float = 1.0 / 16.0
        let k1: Float = 4.0 / 16.0
        let k2: Float = 6.0 / 16.0

        // Horizontal pass (zero outside field boundary).
        for y in 0..<g {
            let row = y * g
            for x in 0..<g {
                var acc = Float(cellCounts[row + x]) * k2
                if x >= 1 { acc += Float(cellCounts[row + x - 1]) * k1 }
                if x + 1 < g { acc += Float(cellCounts[row + x + 1]) * k1 }
                if x >= 2 { acc += Float(cellCounts[row + x - 2]) * k0 }
                if x + 2 < g { acc += Float(cellCounts[row + x + 2]) * k0 }
                temp[row + x] = acc
            }
        }

        // Vertical pass.
        for y in 0..<g {
            let row = y * g
            for x in 0..<g {
                var acc = temp[row + x] * k2
                if y >= 1 { acc += temp[(y - 1) * g + x] * k1 }
                if y + 1 < g { acc += temp[(y + 1) * g + x] * k1 }
                if y >= 2 { acc += temp[(y - 2) * g + x] * k0 }
                if y + 2 < g { acc += temp[(y + 2) * g + x] * k0 }
                out[row + x] = acc
            }
        }

        return out
    }

    /// Marching squares at powers of two in smoothed tracks/cell, suppressing zero and resolving
    /// saddles (`mask == 5` and `mask == 10`) using the bilinear asymptotic decider with fixed ties.
    internal static func extractContours(smoothedDensity: [Float], dimension g: Int) -> [SoundMapContour] {
        guard g >= 2, smoothedDensity.count == g * g else { return [] }
        var maxVal: Float = 0.0
        for v in smoothedDensity where v > maxVal {
            maxVal = v
        }
        guard maxVal > 1e-6 else { return [] }

        let kMax = Int(floor(log2(Double(maxVal))))
        let kMin = max(-4, kMax - 6)
        guard kMin <= kMax else { return [] }

        var contours: [SoundMapContour] = []
        for k in kMin...kMax {
            let level = pow(2.0, Double(k))
            guard level > 0.0, level < Double(maxVal) else { continue }
            let isIndex = (k >= 0 && (k % 2 == 0)) || (k == kMax)
            let (polylines, segCount) = marchingSquaresPolylines(
                field: smoothedDensity,
                dimension: g,
                level: level
            )
            if segCount > 0 {
                contours.append(
                    SoundMapContour(
                        level: level,
                        isIndexContour: isIndex,
                        polylines: polylines,
                        segmentCount: segCount
                    )
                )
            }
        }
        return contours
    }

    private struct EdgeKey: Hashable {
        // axis: 0 = horizontal edge between (x,y)-(x+1,y); 1 = vertical edge between (x,y)-(x,y+1)
        let axis: UInt8
        let x: Int16
        let y: Int16
    }

    internal static func marchingSquaresPolylines(
        field: [Float],
        dimension g: Int,
        level: Double
    ) -> (polylines: [[SIMD2<Float>]], segmentCount: Int) {
        let invG = 1.0 / Double(g)

        struct RawSegment {
            let aKey: EdgeKey
            let bKey: EdgeKey
            let aPt: SIMD2<Float>
            let bPt: SIMD2<Float>
        }

        var segments: [RawSegment] = []

        @inline(__always)
        func interp(_ vA: Double, _ vB: Double) -> Double {
            let denom = vB - vA
            guard abs(denom) > 1e-12 else { return 0.5 }
            return min(1.0, max(0.0, (level - vA) / denom))
        }

        for y in 0..<(g - 1) {
            let r0 = y * g
            let r1 = (y + 1) * g
            let y0 = (Double(y) + 0.5) * invG
            let y1 = (Double(y + 1) + 0.5) * invG

            for x in 0..<(g - 1) {
                let v00 = Double(field[r0 + x])
                let v10 = Double(field[r0 + x + 1])
                let v11 = Double(field[r1 + x + 1])
                let v01 = Double(field[r1 + x])

                var mask = 0
                if v00 >= level { mask |= 1 }
                if v10 >= level { mask |= 2 }
                if v11 >= level { mask |= 4 }
                if v01 >= level { mask |= 8 }
                if mask == 0 || mask == 15 { continue }

                let x0 = (Double(x) + 0.5) * invG
                let x1 = (Double(x + 1) + 0.5) * invG

                func edgeEndpoint(_ edge: Int) -> (EdgeKey, SIMD2<Float>) {
                    switch edge {
                    case 0: // bottom: (x,y) -> (x+1,y)
                        let t = interp(v00, v10)
                        return (
                            EdgeKey(axis: 0, x: Int16(x), y: Int16(y)),
                            SIMD2<Float>(Float(x0 + t * invG), Float(y0))
                        )
                    case 1: // right: (x+1,y) -> (x+1,y+1)
                        let t = interp(v10, v11)
                        return (
                            EdgeKey(axis: 1, x: Int16(x + 1), y: Int16(y)),
                            SIMD2<Float>(Float(x1), Float(y0 + t * invG))
                        )
                    case 2: // top: (x,y+1) -> (x+1,y+1)
                        let t = interp(v01, v11)
                        return (
                            EdgeKey(axis: 0, x: Int16(x), y: Int16(y + 1)),
                            SIMD2<Float>(Float(x0 + t * invG), Float(y1))
                        )
                    default: // left: (x,y) -> (x,y+1)
                        let t = interp(v00, v01)
                        return (
                            EdgeKey(axis: 1, x: Int16(x), y: Int16(y)),
                            SIMD2<Float>(Float(x0), Float(y0 + t * invG))
                        )
                    }
                }

                func emit(_ eA: Int, _ eB: Int) {
                    let (kA, pA) = edgeEndpoint(eA)
                    let (kB, pB) = edgeEndpoint(eB)
                    segments.append(RawSegment(aKey: kA, bKey: kB, aPt: pA, bPt: pB))
                }

                switch mask {
                case 1, 14: emit(3, 0)
                case 2, 13: emit(0, 1)
                case 3, 12: emit(3, 1)
                case 4, 11: emit(1, 2)
                case 6, 9:  emit(0, 2)
                case 7, 8:  emit(3, 2)
                case 5:
                    // Bilinear asymptotic decider with fixed tie (`>= level` connects positive diagonal 00-11).
                    let denom = (v00 + v11) - (v10 + v01)
                    let fSaddle = abs(denom) > 1e-12 ? ((v00 * v11 - v10 * v01) / denom) : (0.25 * (v00 + v10 + v11 + v01))
                    if fSaddle >= level {
                        emit(3, 2)
                        emit(0, 1)
                    } else {
                        emit(3, 0)
                        emit(1, 2)
                    }
                case 10:
                    // Bilinear asymptotic decider with fixed tie (`>= level` connects positive diagonal 10-01).
                    let denom = (v00 + v11) - (v10 + v01)
                    let fSaddle = abs(denom) > 1e-12 ? ((v00 * v11 - v10 * v01) / denom) : (0.25 * (v00 + v10 + v11 + v01))
                    if fSaddle >= level {
                        emit(3, 0)
                        emit(1, 2)
                    } else {
                        emit(3, 2)
                        emit(0, 1)
                    }
                default:
                    break
                }
            }
        }

        guard !segments.isEmpty else { return ([], 0) }

        // Chain segments deterministically into polylines using exact topological edge keys.
        var adjacency: [EdgeKey: [Int]] = [:]
        adjacency.reserveCapacity(segments.count * 2)
        for (idx, seg) in segments.enumerated() {
            adjacency[seg.aKey, default: []].append(idx)
            adjacency[seg.bKey, default: []].append(idx)
        }

        var used = [Bool](repeating: false, count: segments.count)
        var polylines: [[SIMD2<Float>]] = []

        for startIdx in 0..<segments.count where !used[startIdx] {
            used[startIdx] = true
            let seed = segments[startIdx]
            var points: [SIMD2<Float>] = [seed.aPt, seed.bPt]
            var headKey = seed.aKey
            var tailKey = seed.bKey

            // Extend forward from tailKey.
            while true {
                guard let candidates = adjacency[tailKey],
                      let nextIdx = candidates.first(where: { !used[$0] }) else {
                    break
                }
                used[nextIdx] = true
                let seg = segments[nextIdx]
                if seg.aKey == tailKey {
                    points.append(seg.bPt)
                    tailKey = seg.bKey
                } else {
                    points.append(seg.aPt)
                    tailKey = seg.aKey
                }
                if tailKey == headKey { break }
            }

            // Extend backward from headKey if open.
            if tailKey != headKey {
                var prefixPts: [SIMD2<Float>] = []
                while true {
                    guard let candidates = adjacency[headKey],
                          let prevIdx = candidates.first(where: { !used[$0] }) else {
                        break
                    }
                    used[prevIdx] = true
                    let seg = segments[prevIdx]
                    if seg.aKey == headKey {
                        prefixPts.append(seg.bPt)
                        headKey = seg.bKey
                    } else {
                        prefixPts.append(seg.aPt)
                        headKey = seg.aKey
                    }
                    if headKey == tailKey { break }
                }
                if !prefixPts.isEmpty {
                    points = prefixPts.reversed() + points
                }
            }

            polylines.append(points)
        }

        return (polylines, segments.count)
    }
}
