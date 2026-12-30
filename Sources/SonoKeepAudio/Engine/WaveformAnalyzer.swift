import Foundation
import Accelerate
import SonoKeepCore

/// Extracted normalized peak, RMS, and optional 3-band Linkwitz–Riley spectral energy envelopes.
public struct WaveformEnvelope: Codable, Sendable, Equatable {
    public let peaks: [Float]
    public let rms: [Float]
    public let sampleRate: Double
    public let durationSeconds: Double
    public let spectralBins: [SpectralWaveformBin]?
    public let spectralVersion: Int?
    public let legacyPeaks: [Float]?

    public init(
        peaks: [Float],
        rms: [Float],
        sampleRate: Double,
        durationSeconds: Double,
        spectralBins: [SpectralWaveformBin]? = nil,
        spectralVersion: Int? = nil,
        legacyPeaks: [Float]? = nil
    ) {
        self.peaks = peaks
        self.rms = rms
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
        self.spectralBins = spectralBins
        self.spectralVersion = spectralVersion
        self.legacyPeaks = legacyPeaks
    }

    private enum CodingKeys: String, CodingKey {
        case peaks, rms, sampleRate, durationSeconds, spectralBins, spectralVersion, legacyPeaks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.peaks = try c.decode([Float].self, forKey: .peaks)
        self.rms = try c.decode([Float].self, forKey: .rms)
        self.sampleRate = try c.decode(Double.self, forKey: .sampleRate)
        self.durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        self.spectralBins = try c.decodeIfPresent([SpectralWaveformBin].self, forKey: .spectralBins)
        self.spectralVersion = try c.decodeIfPresent(Int.self, forKey: .spectralVersion)
        self.legacyPeaks = try c.decodeIfPresent([Float].self, forKey: .legacyPeaks)
    }
}

/// Fast asynchronous waveform peak & RMS analyzer powered by Apple `Accelerate` (`vDSP_rmsqv` & `vDSP_maxmgv`),
/// supporting all formats in `AudioDecoderFactory` as well as CUE sub-track windows.
public final class WaveformAnalyzer: Sendable {
    /// Result of a single-pass unified waveform decode yielding both the canonical spectral envelope
    /// and the exact legacy SQLite peak bins (typically 360) without decoding the audio file twice.
    public struct UnifiedAnalysisResult: Sendable, Equatable {
        public let envelope: WaveformEnvelope
        public let legacyPeaks: [Float]
        public let servedFromCache: Bool
    }

    /// Bounded hierarchical peak/RMS streaming accumulator matching `SpectralWaveformAccumulator`'s
    /// exact temporal bucket boundaries (`streamingFramesPerBucket = 256`, max `2 * targetBuckets`).
    public struct BoundedAmplitudeAccumulator: Sendable {
        public struct Bucket: Sendable {
            public var peak: Float = 0
            public var sumSq: Double = 0
            public var frameCount: Int64 = 0
        }

        public let targetBuckets: Int
        public private(set) var buckets: [Bucket] = []
        private var current = Bucket()
        public private(set) var framesPerBucket: Int64 = 256
        private var framesInCurrent: Int64 = 0

        public init(targetBuckets: Int) {
            self.targetBuckets = max(1, targetBuckets)
            self.buckets.reserveCapacity(self.targetBuckets * 2)
        }

        public mutating func consumeMonoMagnitudes(_ magnitudes: UnsafeBufferPointer<Float>, frameCount: Int) {
            guard frameCount > 0, let base = magnitudes.baseAddress else { return }
            let count = min(frameCount, magnitudes.count)
            for i in 0..<count {
                let m = base[i].isFinite ? abs(base[i]) : 0
                if m > current.peak { current.peak = m }
                current.sumSq += Double(m) * Double(m)
                current.frameCount += 1
                framesInCurrent += 1

                if framesInCurrent >= framesPerBucket {
                    buckets.append(current)
                    current = Bucket()
                    framesInCurrent = 0
                    if buckets.count >= targetBuckets * 2 {
                        compact()
                    }
                }
            }
        }

        public mutating func finalize() -> (peaks: [Float], rms: [Float]) {
            if framesInCurrent > 0 {
                buckets.append(current)
                current = Bucket()
                framesInCurrent = 0
            }
            guard !buckets.isEmpty else {
                return (Array(repeating: 0, count: targetBuckets), Array(repeating: 0, count: targetBuckets))
            }
            let srcCount = buckets.count
            var peaks = [Float](repeating: 0, count: targetBuckets)
            var rms = [Float](repeating: 0, count: targetBuckets)
            let ratio = Double(srcCount) / Double(targetBuckets)
            for i in 0..<targetBuckets {
                let start = Int(floor(Double(i) * ratio))
                let end = max(start + 1, min(srcCount, Int(ceil(Double(i + 1) * ratio))))
                var p: Float = 0
                var sumSq = 0.0
                var frames: Int64 = 0
                for j in start..<end {
                    let b = buckets[j]
                    if b.peak > p { p = b.peak }
                    sumSq += b.sumSq
                    frames += b.frameCount
                }
                peaks[i] = p
                rms[i] = frames > 0 ? Float(sqrt(sumSq / Double(frames))) : 0
            }
            return (peaks, rms)
        }

        private mutating func compact() {
            var compacted: [Bucket] = []
            compacted.reserveCapacity((buckets.count + 1) / 2)
            var i = 0
            while i < buckets.count {
                var a = buckets[i]
                if i + 1 < buckets.count {
                    let b = buckets[i + 1]
                    if b.peak > a.peak { a.peak = b.peak }
                    a.sumSq += b.sumSq
                    a.frameCount += b.frameCount
                }
                compacted.append(a)
                i += 2
            }
            buckets = compacted
            framesPerBucket *= 2
        }
    }

    public static let defaultBinCount = 480

    /// Optional instrumentation hook invoked around decoder execution (used by concurrency regression tests).
    public nonisolated(unsafe) static var onDecoderLifecycleForTesting: (@Sendable (_ isStarting: Bool, _ path: String) -> Void)?

    public init() {}

    /// Extracts normalized peak bins in `0...1` for a `Track` (honoring `cueStartSeconds` / `cueEndSeconds`).
    public func extractPeaks(for track: Track, bins: Int = defaultBinCount) async throws -> [Float] {
        let envelope = try await analyze(for: track, bins: bins)
        return envelope.peaks
    }

    /// Extracts both normalized peak, RMS, and optional 3-band spectral envelopes for a `Track`.
    public func analyze(
        for track: Track,
        bins: Int = defaultBinCount,
        includeSpectral: Bool = false
    ) async throws -> WaveformEnvelope {
        let url = URL(fileURLWithPath: track.filePath)
        let fmt = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        return try await analyze(
            url: url,
            format: fmt,
            startSeconds: track.cueStartSeconds,
            endSeconds: track.cueEndSeconds,
            bins: bins,
            includeSpectral: includeSpectral
        )
    }

    /// Extracts canonical 1,536-bucket spectral waveform envelope using the bounded disposable disk cache when available.
    public func analyzeSpectral(
        for track: Track,
        cache: SpectralWaveformCache? = nil,
        bins: Int = SpectralWaveformLayout.canonicalAnalysisBuckets
    ) async throws -> WaveformEnvelope {
        let unified = try await analyzeUnified(for: track, cache: cache, bins: bins, legacyPeakBins: 360)
        return unified.envelope
    }

    /// Single-pass unified analysis returning BOTH the canonical spectral envelope (typically 1,536 bins)
    /// and the exact legacy peak envelope (typically 360 bins) in one cancellable decoder pass.
    /// Cache hits return the exact persisted legacy peaks element-for-element without opening a decoder.
    public func analyzeUnified(
        for track: Track,
        cache: SpectralWaveformCache? = nil,
        bins: Int = SpectralWaveformLayout.canonicalAnalysisBuckets,
        legacyPeakBins: Int = 360
    ) async throws -> UnifiedAnalysisResult {
        let targetBins = max(1, bins)
        let targetLegacy = max(1, legacyPeakBins)
        // Asks the drive for the size and the date of the song.
        let key = await FileReading.run {
            SpectralWaveformCache.CacheKey.forTrack(track, bucketCount: targetBins, legacyPeakCount: targetLegacy)
        }
        if let cached = cache?.load(for: key),
           let exactLegacy = cached.legacyPeaks,
           exactLegacy.count == targetLegacy {
            return UnifiedAnalysisResult(envelope: cached, legacyPeaks: exactLegacy, servedFromCache: true)
        }
        let url = URL(fileURLWithPath: track.filePath)
        let fmt = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        let work = Task.detached(priority: .utility) {
            try await FileReading.run {
                try Self.analyzeSyncUnified(
                    url: url,
                    format: fmt,
                    startSeconds: track.cueStartSeconds,
                    endSeconds: track.cueEndSeconds,
                    bins: targetBins,
                    includeSpectral: true,
                    legacyPeakBins: targetLegacy
                )
            }
        }
        let (envelope, legacyPeaks) = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        cache?.store(envelope, for: key)
        return UnifiedAnalysisResult(envelope: envelope, legacyPeaks: legacyPeaks, servedFromCache: false)
    }

    /// Extracts normalized peak, RMS, and optional 3-band spectral envelopes for an audio URL and optional CUE sub-window.
    /// Explicitly propagates structured-concurrency cancellation into detached decoding work.
    public func analyze(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        bins: Int = defaultBinCount,
        includeSpectral: Bool = false
    ) async throws -> WaveformEnvelope {
        let targetBins = max(1, bins)
        let work = Task.detached(priority: .utility) {
            try Self.analyzeSyncUnified(
                url: url,
                format: format,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                bins: targetBins,
                includeSpectral: includeSpectral,
                legacyPeakBins: nil
            ).0
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func analyzeSyncUnified(
        url: URL,
        format: AudioFormat?,
        startSeconds: Double?,
        endSeconds: Double?,
        bins: Int,
        includeSpectral: Bool,
        legacyPeakBins: Int?
    ) throws -> (WaveformEnvelope, [Float]) {
        onDecoderLifecycleForTesting?(true, url.path)
        defer { onDecoderLifecycleForTesting?(false, url.path) }

        let decoder = try AudioDecoderFactory.open(
            url: url,
            format: format,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            preferDoP: false,
            decimationFactor: .factor32
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let channels = max(1, fmt.channels)
        let chunkFrames = 8192
        var interleaved = [Float](repeating: 0, count: chunkFrames * channels)
        var monoMag = [Float](repeating: 0, count: chunkFrames)
        var spectralAccum: SpectralWaveformAccumulator? = includeSpectral
            ? SpectralWaveformAccumulator(
                sampleRate: fmt.sampleRate,
                channels: channels,
                targetBuckets: bins,
                totalKnownFrames: fmt.totalFrames > 0 ? fmt.totalFrames : nil
            )
            : nil

        if fmt.totalFrames > 0 {
            let totalFrames = Double(fmt.totalFrames)
            var peakBins = [Float](repeating: 0, count: bins)
            var sumSqBins = [Double](repeating: 0, count: bins)
            var countBins = [Int](repeating: 0, count: bins)
            let legacyCount = legacyPeakBins ?? 0
            var legacyPeaks = legacyCount > 0 ? [Float](repeating: 0, count: legacyCount) : []

            var globalFrame: Int64 = 0

            while true {
                try Task.checkCancellation()
                let framesRead = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
                }
                guard framesRead > 0 else { break }

                // Process original signed PCM independently per channel BEFORE absolute-value peak reduction!
                if spectralAccum != nil {
                    interleaved.withUnsafeBufferPointer { buf in
                        spectralAccum?.consumeInterleaved(buf, frameCount: framesRead)
                    }
                }

                // Collapse channels to per-frame mono magnitude for vDSP peak/RMS calculations
                if channels == 1 {
                    for i in 0..<framesRead {
                        monoMag[i] = abs(interleaved[i])
                    }
                } else {
                    for i in 0..<framesRead {
                        let base = i * channels
                        var maxCh: Float = 0
                        for c in 0..<channels {
                            let v = abs(interleaved[base + c])
                            if v > maxCh { maxCh = v }
                        }
                        monoMag[i] = maxCh
                    }
                }

                // Partition this chunk across output bins using vDSP_maxmgv & vDSP_rmsqv
                var cursor = 0
                while cursor < framesRead {
                    let absFrame = globalFrame + Int64(cursor)
                    let binIdx = max(0, min(bins - 1, Int(min(Double(bins - 1), max(0.0, Double(absFrame) * Double(bins) / totalFrames)))))
                    let nextBinStartFrame = Self.nextBinBoundaryFrame(binIndex: binIdx, binCount: bins, totalFrames: fmt.totalFrames)
                    let framesUntilNextBin = max(1, Int(clamping: nextBinStartFrame - absFrame))
                    let sliceCount = min(framesRead - cursor, framesUntilNextBin)

                    var slicePeak: Float = 0
                    var sliceRMS: Float = 0
                    monoMag.withUnsafeBufferPointer { buf in
                        let ptr = buf.baseAddress!.advanced(by: cursor)
                        vDSP_maxmgv(ptr, 1, &slicePeak, vDSP_Length(sliceCount))
                        vDSP_rmsqv(ptr, 1, &sliceRMS, vDSP_Length(sliceCount))
                    }

                    if slicePeak > peakBins[binIdx] {
                        peakBins[binIdx] = slicePeak
                    }
                    sumSqBins[binIdx] += Double(sliceRMS * sliceRMS) * Double(sliceCount)
                    countBins[binIdx] += sliceCount

                    cursor += sliceCount
                }

                // Accumulate exact legacy peak bins during the same decoder pass (zero extra decode)
                if legacyCount > 0 {
                    var legCursor = 0
                    while legCursor < framesRead {
                        let absFrame = globalFrame + Int64(legCursor)
                        let binIdx = max(0, min(legacyCount - 1, Int(min(Double(legacyCount - 1), max(0.0, Double(absFrame) * Double(legacyCount) / totalFrames)))))
                        let nextBinStart = Self.nextBinBoundaryFrame(binIndex: binIdx, binCount: legacyCount, totalFrames: fmt.totalFrames)
                        let untilNext = max(1, Int(clamping: nextBinStart - absFrame))
                        let sliceCount = min(framesRead - legCursor, untilNext)
                        var slicePeak: Float = 0
                        monoMag.withUnsafeBufferPointer { buf in
                            vDSP_maxmgv(buf.baseAddress!.advanced(by: legCursor), 1, &slicePeak, vDSP_Length(sliceCount))
                        }
                        if slicePeak > legacyPeaks[binIdx] {
                            legacyPeaks[binIdx] = slicePeak
                        }
                        legCursor += sliceCount
                    }
                }

                globalFrame += Int64(framesRead)
            }

            var rmsBins = [Float](repeating: 0, count: bins)
            for i in 0..<bins where countBins[i] > 0 {
                rmsBins[i] = Float(sqrt(sumSqBins[i] / Double(countBins[i])))
            }

            normalizeEnvelope(&rmsBins, loudest: peakBins.max() ?? 0)
            normalizeEnvelope(&peakBins)
            if legacyCount > 0 {
                normalizeEnvelope(&legacyPeaks)
            }
            let spectralBins = spectralAccum?.finalize()

            let envelope = WaveformEnvelope(
                peaks: peakBins,
                rms: rmsBins,
                sampleRate: fmt.sampleRate,
                durationSeconds: Double(globalFrame) / max(1.0, fmt.sampleRate),
                spectralBins: spectralBins,
                spectralVersion: spectralBins != nil ? SpectralWaveformLayout.currentSpectralVersion : nil,
                legacyPeaks: legacyCount > 0 ? legacyPeaks : nil
            )
            return (envelope, legacyPeaks)
        } else {
            // Unknown total frame length: bounded hierarchical peak/RMS accumulator sharing
            // identical temporal compaction boundaries with SpectralWaveformAccumulator.
            var ampAccum = BoundedAmplitudeAccumulator(targetBuckets: bins)
            var totalFramesRead: Int64 = 0

            while true {
                try Task.checkCancellation()
                let framesRead = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
                }
                guard framesRead > 0 else { break }

                if spectralAccum != nil {
                    interleaved.withUnsafeBufferPointer { buf in
                        spectralAccum?.consumeInterleaved(buf, frameCount: framesRead)
                    }
                }

                for i in 0..<framesRead {
                    let base = i * channels
                    var maxCh: Float = 0
                    for c in 0..<channels {
                        let v = abs(interleaved[base + c])
                        if v > maxCh { maxCh = v }
                    }
                    monoMag[i] = maxCh
                }

                monoMag.withUnsafeBufferPointer { buf in
                    ampAccum.consumeMonoMagnitudes(buf, frameCount: framesRead)
                }
                totalFramesRead += Int64(framesRead)
            }

            var (peakBins, rmsBins) = ampAccum.finalize()
            normalizeEnvelope(&rmsBins, loudest: peakBins.max() ?? 0)
            normalizeEnvelope(&peakBins)
            let spectralBins = spectralAccum?.finalize()
            let legacyPeaks: [Float] = legacyPeakBins.map { Self.resampleBins(peakBins, to: $0) } ?? []

            let envelope = WaveformEnvelope(
                peaks: peakBins,
                rms: rmsBins,
                sampleRate: fmt.sampleRate,
                durationSeconds: Double(totalFramesRead) / max(1.0, fmt.sampleRate),
                spectralBins: spectralBins,
                spectralVersion: spectralBins != nil ? SpectralWaveformLayout.currentSpectralVersion : nil,
                legacyPeaks: legacyPeakBins != nil ? legacyPeaks : nil
            )
            return (envelope, legacyPeaks)
        }
    }

    /// Scales to `loudest`, or to the largest value. Peaks and RMS of a song share one scale: they are drawn over each
    /// other, and the distance between them is what shows how dynamic the music is.
    private static func normalizeEnvelope(_ values: inout [Float], loudest: Float? = nil) {
        guard !values.isEmpty else { return }
        var maxVal: Float = 0
        vDSP_maxv(values, 1, &maxVal, vDSP_Length(values.count))
        maxVal = loudest ?? maxVal
        guard maxVal > 1e-6 else {
            for i in 0..<values.count { values[i] = 0 }
            return
        }
        var scale = 1.0 / maxVal
        // Use a separate destination buffer: passing `values` as both the input array and the
        // `inout` output violates Swift exclusivity (overlapping read/write access).
        let source = values
        var scaled = [Float](repeating: 0, count: source.count)
        vDSP_vsmul(source, 1, &scale, &scaled, 1, vDSP_Length(source.count))
        for i in 0..<scaled.count {
            scaled[i] = max(0.0, min(1.0, scaled[i]))
        }
        values = scaled
    }

    private static func resampleBins(_ source: [Float], to targetCount: Int) -> [Float] {
        guard !source.isEmpty else { return Array(repeating: 0, count: targetCount) }
        if source.count == targetCount { return source }
        var output = [Float](repeating: 0, count: targetCount)
        let ratio = Double(source.count) / Double(targetCount)
        for i in 0..<targetCount {
            let start = Int(floor(Double(i) * ratio))
            let end = max(start + 1, min(source.count, Int(ceil(Double(i + 1) * ratio))))
            var maxV: Float = 0
            for j in start..<end {
                if source[j] > maxV { maxV = source[j] }
            }
            output[i] = maxV
        }
        return output
    }

    /// Safely computes the exclusive end frame boundary for `binIndex` in `0..<binCount`
    /// without allowing `Double(Int64.max)` (`2^63`) or floating-point rounding to trap `Int64(_:)`.
    internal static func nextBinBoundaryFrame(binIndex: Int, binCount: Int, totalFrames: Int64) -> Int64 {
        guard totalFrames > 0, binCount > 0 else { return 0 }
        if binIndex + 1 >= binCount {
            return totalFrames
        }
        // Multiplied first: the other way round is rounded differently, and a bar would end one frame too late.
        let raw = ceil(Double(binIndex + 1) * Double(totalFrames) / Double(binCount))
        guard raw.isFinite, raw > 0 else { return 0 }
        if raw >= Double(Int64.max) {
            return totalFrames
        }
        return min(totalFrames, max(0, Int64(raw)))
    }
}
