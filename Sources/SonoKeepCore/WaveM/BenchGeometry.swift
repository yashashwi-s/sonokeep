import CoreGraphics
import Foundation

// MARK: - Wave M Scene II ("Hold") Shared Audio/UI Bench Contracts & Pure Geometry

/// Signal source inspected by the linked time/frequency bench.
/// `mid = (L + R) / 2`, `side = (L - R) / 2`.
public enum BenchSource: String, Codable, Sendable, CaseIterable, Hashable {
    case left
    case right
    case mid
    case side

    public var shortLabel: String {
        switch self {
        case .left: return "L"
        case .right: return "R"
        case .mid: return "M"
        case .side: return "S"
        }
    }
}

/// Oscilloscope trigger acquisition policy.
public enum BenchTriggerMode: String, Codable, Sendable, CaseIterable, Hashable {
    case auto
    case normal
    case single
}

/// Audition selection for the isolated pre-crossfeed listening bench.
public enum CrossfeedListen: String, Codable, Sendable, CaseIterable, Hashable {
    case dry
    case wet
    case difference
}

/// Immutable user configuration for the Hold bench.
public struct BenchSettings: Codable, Sendable, Equatable, Hashable {
    public static let defaultTriggerHysteresis: Float = 0.005

    public var source: BenchSource
    public var triggerMode: BenchTriggerMode
    public var triggerLevel: Float
    public var triggerRising: Bool
    public var triggerHoldoffSamples: Int
    public var msPerDiv: Double
    public var fsPerDiv: Float
    public var longFFTMode: Bool
    public var flatWaterfall: Bool
    public var isHeld: Bool

    public static let `default` = BenchSettings()

    public init(
        source: BenchSource = .mid,
        triggerMode: BenchTriggerMode = .auto,
        triggerLevel: Float = 0.0,
        triggerRising: Bool = true,
        triggerHoldoffSamples: Int = 0,
        msPerDiv: Double = 1.0,
        fsPerDiv: Float = 0.25,
        longFFTMode: Bool = false,
        flatWaterfall: Bool = false,
        isHeld: Bool = false
    ) {
        self.source = source
        self.triggerMode = triggerMode
        self.triggerLevel = triggerLevel.isFinite ? max(-1.0, min(1.0, triggerLevel)) : 0.0
        self.triggerRising = triggerRising
        self.triggerHoldoffSamples = max(0, triggerHoldoffSamples)
        self.msPerDiv = (msPerDiv.isFinite && msPerDiv > 0.0) ? min(10.0, max(0.1, msPerDiv)) : 1.0
        self.fsPerDiv = (fsPerDiv.isFinite && fsPerDiv > 0.0) ? min(1.0, max(0.01, fsPerDiv)) : 0.25
        self.longFFTMode = longFFTMode
        self.flatWaterfall = flatWaterfall
        self.isHeld = isHeld
    }
}

/// Contiguous captured PCM frame span within a single audio render epoch,
/// carrying optional track-relative source-time provenance for Hold -> Rehearsal handoff.
public struct BenchSlice: Codable, Sendable, Equatable, Hashable {
    public let epoch: UInt64
    public let startOutputFrame: UInt64
    public let frameCount: Int
    public let sampleRate: Double
    public let trackID: UUID?
    public let mediaStartSeconds: Double?
    public let mediaEndSeconds: Double?
    public let isContinuityReliable: Bool
    public let discontinuityReason: String?

    public init(
        epoch: UInt64,
        startOutputFrame: UInt64,
        frameCount: Int,
        sampleRate: Double,
        trackID: UUID? = nil,
        mediaStartSeconds: Double? = nil,
        mediaEndSeconds: Double? = nil,
        isContinuityReliable: Bool = true,
        discontinuityReason: String? = nil
    ) {
        self.epoch = epoch
        self.startOutputFrame = startOutputFrame
        self.frameCount = max(0, frameCount)
        self.sampleRate = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 48_000.0
        self.trackID = trackID
        self.mediaStartSeconds = mediaStartSeconds
        self.mediaEndSeconds = mediaEndSeconds
        self.isContinuityReliable = isContinuityReliable
        self.discontinuityReason = discontinuityReason
    }

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0.0 }
        return Double(frameCount) / sampleRate
    }

    /// `true` only when the captured span has verified continuity, a track identity,
    /// and a valid media interval exceeding `TrackPracticeLoop.minimumLoopDurationSeconds` (250 ms).
    public var canTransferToRehearsal: Bool {
        guard isContinuityReliable,
              trackID != nil,
              let start = mediaStartSeconds,
              let end = mediaEndSeconds,
              start.isFinite,
              end.isFinite,
              start >= 0.0 else {
            return false
        }
        return (end - start) > TrackPracticeLoop.minimumLoopDurationSeconds
    }
}

/// Immutable snapshot delivered from the audio bench worker to macOS/iOS views.
public struct BenchFrame: Sendable, Equatable {
    public let frameID: UInt64
    public let epoch: UInt64
    public let outputFrameIndex: UInt64
    public let sampleRate: Double
    public let source: BenchSource
    public let triggerLocked: Bool
    public let triggerCrossingOffset: Double?
    public let cycleJitterSamples: Double?
    public let scopeSamples: [Float]
    public let fftMagnitudesDB: [Float]
    public let fftSize: Int
    public let fftBinSpacingHz: Double
    public let waterfallRidges: [[Float]]
    public let ridgeTimestamps: [Double]
    public let droppedGapCount: UInt64
    public let isUncertainMapping: Bool
    public let activeSelection: MusicSelection?
    public let slice: BenchSlice?

    public init(
        frameID: UInt64,
        epoch: UInt64,
        outputFrameIndex: UInt64,
        sampleRate: Double,
        source: BenchSource,
        triggerLocked: Bool,
        triggerCrossingOffset: Double? = nil,
        cycleJitterSamples: Double? = nil,
        scopeSamples: [Float],
        fftMagnitudesDB: [Float],
        fftSize: Int,
        fftBinSpacingHz: Double,
        waterfallRidges: [[Float]] = [],
        ridgeTimestamps: [Double] = [],
        droppedGapCount: UInt64 = 0,
        isUncertainMapping: Bool = false,
        activeSelection: MusicSelection? = nil,
        slice: BenchSlice? = nil
    ) {
        self.frameID = frameID
        self.epoch = epoch
        self.outputFrameIndex = outputFrameIndex
        self.sampleRate = sampleRate
        self.source = source
        self.triggerLocked = triggerLocked
        self.triggerCrossingOffset = triggerCrossingOffset
        self.cycleJitterSamples = cycleJitterSamples
        self.scopeSamples = scopeSamples
        self.fftMagnitudesDB = fftMagnitudesDB
        self.fftSize = fftSize
        self.fftBinSpacingHz = fftBinSpacingHz
        self.waterfallRidges = waterfallRidges
        self.ridgeTimestamps = ridgeTimestamps
        self.droppedGapCount = droppedGapCount
        self.isUncertainMapping = isUncertainMapping
        self.activeSelection = activeSelection
        self.slice = slice
    }
}

/// Per-pixel vertical excursion span produced by min/max oscilloscope decimation.
public struct ScopeColumnSpan: Sendable, Equatable, Hashable {
    public let min: Float
    public let max: Float

    public init(min: Float, max: Float) {
        self.min = min
        self.max = max
    }
}

/// Log-projected column reading containing the actual maximum FFT bin inside that column's Hz range.
public struct LogSpectrumColumnReading: Sendable, Equatable, Hashable {
    public let columnIndex: Int
    public let peakDB: Float
    public let peakFrequencyHz: Double
    public let binIndex: Int

    public init(columnIndex: Int, peakDB: Float, peakFrequencyHz: Double, binIndex: Int) {
        self.columnIndex = columnIndex
        self.peakDB = peakDB
        self.peakFrequencyHz = peakFrequencyHz
        self.binIndex = binIndex
    }
}

/// Oblique waterfall ridge geometry ready for Canvas or Metal back-to-front paper occlusion.
public struct ObliqueRidgePolygon: Sendable, Equatable {
    /// Open polyline representing the inked ridge crest.
    public let tracePoints: [CGPoint]
    /// Closed polygon from the ridge crest down to `baselineY` for back-to-front paper fills.
    public let fillPolygon: [CGPoint]
    public let baselineY: Double
    public let rowIndex: Int

    public init(
        tracePoints: [CGPoint],
        fillPolygon: [CGPoint],
        baselineY: Double,
        rowIndex: Int
    ) {
        self.tracePoints = tracePoints
        self.fillPolygon = fillPolygon
        self.baselineY = baselineY
        self.rowIndex = rowIndex
    }
}

/// Pure, platform-agnostic geometry and mapping math for the Wave M Hold bench.
public enum BenchGeometry: Sendable {
    public static let defaultMinFrequencyHz: Double = 20.0
    public static let defaultMaxFrequencyHz: Double = 20_000.0
    public static let defaultMinDB: Float = -100.0
    public static let defaultMaxDB: Float = 0.0
    public static let defaultObliqueSkewFraction: Double = 0.08
    public static let defaultRidgeHeightFraction: Double = 0.28

    /// Recommended power-of-two FFT window size matching Section 3.II:
    /// - 44.1 / 48 kHz -> 4096
    /// - 88.2 / 96 kHz -> 8192
    /// - 176.4 / 192 kHz -> 16384
    /// - Other rates -> closest power of two to 85 ms.
    /// Long mode doubles the window size; result is clamped to `1024...32768`.
    public static func recommendedFFTSize(sampleRate: Double, longMode: Bool = false) -> Int {
        let validRate = (sampleRate.isFinite && sampleRate > 0.0) ? sampleRate : 48_000.0
        let base: Int
        if abs(validRate - 44_100.0) <= 500.0 || abs(validRate - 48_000.0) <= 500.0 {
            base = 4_096
        } else if abs(validRate - 88_200.0) <= 1_000.0 || abs(validRate - 96_000.0) <= 1_000.0 {
            base = 8_192
        } else if abs(validRate - 176_400.0) <= 2_000.0 || abs(validRate - 192_000.0) <= 2_000.0 {
            base = 16_384
        } else {
            let target = validRate * 0.085
            let log2Target = log2(max(1.0, target))
            let exponent = Int(log2Target.rounded())
            base = 1 << max(10, min(15, exponent))
        }
        let scaled = longMode ? (base * 2) : base
        return max(1_024, min(32_768, scaled))
    }

    /// Decimates `samples` into `pixelWidth` contiguous min/max spans so no transient peak is dropped.
    /// When `samples.count <= pixelWidth`, preserves every real sample verbatim as a `(s, s)` span.
    public static func decimateMinMax(samples: [Float], pixelWidth: Int) -> [ScopeColumnSpan] {
        guard !samples.isEmpty, pixelWidth > 0 else { return [] }
        let count = samples.count
        if count <= pixelWidth {
            return samples.map { raw in
                let finite = raw.isFinite ? raw : 0.0
                return ScopeColumnSpan(min: finite, max: finite)
            }
        }

        var result: [ScopeColumnSpan] = []
        result.reserveCapacity(pixelWidth)
        for col in 0..<pixelWidth {
            let start = (col * count) / pixelWidth
            let end = max(start + 1, min(count, ((col + 1) * count) / pixelWidth))
            var lo = Float.greatestFiniteMagnitude
            var hi = -Float.greatestFiniteMagnitude
            var foundFinite = false
            for idx in start..<end {
                let v = samples[idx]
                guard v.isFinite else { continue }
                if v < lo { lo = v }
                if v > hi { hi = v }
                foundFinite = true
            }
            if foundFinite {
                result.append(ScopeColumnSpan(min: lo, max: hi))
            } else {
                result.append(ScopeColumnSpan(min: 0.0, max: 0.0))
            }
        }
        return result
    }

    /// Projects a linear frequency in Hz onto a logarithmic horizontal ruler `[0, width]`.
    public static func logFrequencyX(
        hz: Double,
        minHz: Double = defaultMinFrequencyHz,
        maxHz: Double = defaultMaxFrequencyHz,
        width: Double
    ) -> Double {
        guard width.isFinite, width > 0.0,
              minHz.isFinite, maxHz.isFinite,
              minHz > 0.0, maxHz > minHz,
              hz.isFinite, hz > 0.0 else {
            return 0.0
        }
        let clamped = min(maxHz, max(minHz, hz))
        let t = log2(clamped / minHz) / log2(maxHz / minHz)
        return min(width, max(0.0, t * width))
    }

    /// Inverse of `logFrequencyX`: returns the exact frequency in Hz for horizontal coordinate `x`.
    public static func frequencyHz(
        forX x: Double,
        minHz: Double = defaultMinFrequencyHz,
        maxHz: Double = defaultMaxFrequencyHz,
        width: Double
    ) -> Double {
        guard width.isFinite, width > 0.0,
              minHz.isFinite, maxHz.isFinite,
              minHz > 0.0, maxHz > minHz,
              x.isFinite else {
            return minHz
        }
        let t = min(1.0, max(0.0, x / width))
        return minHz * pow(maxHz / minHz, t)
    }

    /// Maps linear FFT magnitude bins (`k = 0...N/2`) onto `columnCount` logarithmic pixel columns.
    /// Each populated column reports the actual maximum bin in its frequency range; empty columns
    /// remain `nil` (no interpolated or fabricated readings).
    public static func mapLinearBinsToLogColumns(
        magnitudesDB: [Float],
        sampleRate: Double,
        fftSize: Int,
        columnCount: Int,
        minHz: Double = defaultMinFrequencyHz,
        maxHz: Double? = nil,
        includeDC: Bool = false
    ) -> [LogSpectrumColumnReading?] {
        guard !magnitudesDB.isEmpty,
              sampleRate.isFinite, sampleRate > 0.0,
              fftSize >= 2,
              columnCount > 0 else {
            return []
        }
        let nyquist = sampleRate * 0.5
        let upperHz = min(nyquist, maxHz ?? min(defaultMaxFrequencyHz, nyquist))
        let lowerHz = max(1e-3, min(minHz, upperHz * 0.5))
        guard upperHz > lowerHz else {
            return Array(repeating: nil, count: columnCount)
        }

        let binSpacing = sampleRate / Double(fftSize)
        let startBin = includeDC ? 0 : 1
        let maxBin = min(magnitudesDB.count - 1, fftSize / 2)
        guard startBin <= maxBin else {
            return Array(repeating: nil, count: columnCount)
        }

        var columns = Array<LogSpectrumColumnReading?>(repeating: nil, count: columnCount)
        let logSpan = log2(upperHz / lowerHz)

        for k in startBin...maxBin {
            let db = magnitudesDB[k]
            guard db.isFinite else { continue }
            let hz = Double(k) * binSpacing
            let col: Int
            if k == 0 && includeDC {
                col = 0
            } else {
                guard hz >= lowerHz, hz <= upperHz else { continue }
                let t = log2(hz / lowerHz) / logSpan
                col = min(columnCount - 1, max(0, Int((t * Double(columnCount)).rounded(.down))))
            }
            if let existing = columns[col] {
                if db > existing.peakDB {
                    columns[col] = LogSpectrumColumnReading(
                        columnIndex: col,
                        peakDB: db,
                        peakFrequencyHz: hz,
                        binIndex: k
                    )
                }
            } else {
                columns[col] = LogSpectrumColumnReading(
                    columnIndex: col,
                    peakDB: db,
                    peakFrequencyHz: hz,
                    binIndex: k
                )
            }
        }
        return columns
    }

    /// Computes oblique ridge trace and closed occlusion-fill polygon for waterfall row `rowIndex`
    /// (`0` = foremost / newest ridge at bottom, `totalRows - 1` = oldest / receding ridge at top).
    public static func obliqueRidgePolygon(
        ridgeDB: [Float],
        rowIndex: Int,
        totalRows: Int,
        plotSize: CGSize,
        minDB: Float = defaultMinDB,
        maxDB: Float = defaultMaxDB,
        horizontalSkewFraction: Double = defaultObliqueSkewFraction,
        ridgeHeightFraction: Double = defaultRidgeHeightFraction
    ) -> ObliqueRidgePolygon {
        guard !ridgeDB.isEmpty,
              plotSize.width.isFinite, plotSize.width > 0.0,
              plotSize.height.isFinite, plotSize.height > 0.0 else {
            return ObliqueRidgePolygon(tracePoints: [], fillPolygon: [], baselineY: 0.0, rowIndex: rowIndex)
        }

        let safeTotal = max(1, totalRows)
        let clampedRow = max(0, min(safeTotal - 1, rowIndex))
        let age: Double = safeTotal > 1 ? Double(clampedRow) / Double(safeTotal - 1) : 0.0

        let skewFraction = min(0.45, max(0.0, horizontalSkewFraction.isFinite ? horizontalSkewFraction : 0.0))
        let heightFraction = min(0.85, max(0.05, ridgeHeightFraction.isFinite ? ridgeHeightFraction : 0.25))

        let width = Double(plotSize.width)
        let height = Double(plotSize.height)
        let maxPeakHeight = height * heightFraction
        let usableVerticalSpan = max(0.0, height - maxPeakHeight)
        let baselineY = height - age * usableVerticalSpan

        let skewOffsetX = age * width * skewFraction
        let spanWidth = width * (1.0 - skewFraction)
        let dbRange = Double(max(1e-3, maxDB - minDB))

        var trace: [CGPoint] = []
        trace.reserveCapacity(ridgeDB.count)
        let count = ridgeDB.count
        for i in 0..<count {
            let fracX = count > 1 ? Double(i) / Double(count - 1) : 0.5
            let x = skewOffsetX + fracX * spanWidth
            let rawDB = ridgeDB[i].isFinite ? ridgeDB[i] : minDB
            let norm = min(1.0, max(0.0, Double(rawDB - minDB) / dbRange))
            let y = baselineY - norm * maxPeakHeight
            trace.append(CGPoint(x: x, y: y))
        }

        var fill: [CGPoint] = []
        fill.reserveCapacity(trace.count + 2)
        fill.append(contentsOf: trace)
        if let last = trace.last, let first = trace.first {
            fill.append(CGPoint(x: Double(last.x), y: baselineY))
            fill.append(CGPoint(x: Double(first.x), y: baselineY))
        }

        return ObliqueRidgePolygon(
            tracePoints: trace,
            fillPolygon: fill,
            baselineY: baselineY,
            rowIndex: clampedRow
        )
    }

    /// Maps an emitted output frame index onto track-relative media seconds using compensated span origin:
    /// `media = mediaOrigin + (frame - outputOrigin - delayFrames) * effectiveRate / sampleRate`.
    public static func mapOutputFrameToMediaSeconds(
        outputFrame: UInt64,
        outputOrigin: UInt64,
        mediaOriginSeconds: Double,
        delayFrames: Double,
        effectiveMediaRate: Double,
        sampleRate: Double
    ) -> Double? {
        guard mediaOriginSeconds.isFinite,
              delayFrames.isFinite,
              effectiveMediaRate.isFinite, effectiveMediaRate > 0.0,
              sampleRate.isFinite, sampleRate > 0.0 else {
            return nil
        }
        let deltaFrames = Double(Int64(bitPattern: outputFrame &- outputOrigin)) - delayFrames
        return mediaOriginSeconds + (deltaFrames * effectiveMediaRate) / sampleRate
    }
}
