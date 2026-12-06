import Foundation
import Accelerate
import SonoKeepCore

/// Extracted normalized peak and RMS amplitude envelopes for waveform seekbar rendering.
public struct WaveformEnvelope: Codable, Sendable, Equatable {
    public let peaks: [Float]
    public let rms: [Float]
    public let sampleRate: Double
    public let durationSeconds: Double

    public init(peaks: [Float], rms: [Float], sampleRate: Double, durationSeconds: Double) {
        self.peaks = peaks
        self.rms = rms
        self.sampleRate = sampleRate
        self.durationSeconds = durationSeconds
    }
}

/// Fast asynchronous waveform peak & RMS analyzer powered by Apple `Accelerate` (`vDSP_rmsqv` & `vDSP_maxmgv`),
/// supporting all formats in `AudioDecoderFactory` as well as CUE sub-track windows.
public final class WaveformAnalyzer: Sendable {
    public static let defaultBinCount = 480

    public init() {}

    /// Extracts normalized peak bins in `0...1` for a `Track` (honoring `cueStartSeconds` / `cueEndSeconds`).
    public func extractPeaks(for track: Track, bins: Int = defaultBinCount) async throws -> [Float] {
        let envelope = try await analyze(for: track, bins: bins)
        return envelope.peaks
    }

    /// Extracts both normalized peak and RMS envelopes for a `Track`.
    public func analyze(for track: Track, bins: Int = defaultBinCount) async throws -> WaveformEnvelope {
        let url = URL(fileURLWithPath: track.filePath)
        let fmt = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        return try await analyze(
            url: url,
            format: fmt,
            startSeconds: track.cueStartSeconds,
            endSeconds: track.cueEndSeconds,
            bins: bins
        )
    }

    /// Extracts normalized peak and RMS envelopes for an audio URL and optional CUE sub-window.
    public func analyze(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        bins: Int = defaultBinCount
    ) async throws -> WaveformEnvelope {
        let targetBins = max(1, bins)
        return try await Task.detached(priority: .utility) {
            try Self.analyzeSync(
                url: url,
                format: format,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                bins: targetBins
            )
        }.value
    }

    private static func analyzeSync(
        url: URL,
        format: AudioFormat?,
        startSeconds: Double?,
        endSeconds: Double?,
        bins: Int
    ) throws -> WaveformEnvelope {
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

        if fmt.totalFrames > 0 {
            let totalFrames = Double(fmt.totalFrames)
            var peakBins = [Float](repeating: 0, count: bins)
            var sumSqBins = [Double](repeating: 0, count: bins)
            var countBins = [Int](repeating: 0, count: bins)

            var globalFrame: Int64 = 0

            while true {
                try Task.checkCancellation()
                let framesRead = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
                }
                guard framesRead > 0 else { break }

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
                    let binIdx = min(bins - 1, Int(Double(absFrame) * Double(bins) / totalFrames))
                    let nextBinStartFrame = Int64(ceil(Double(binIdx + 1) * totalFrames / Double(bins)))
                    let framesUntilNextBin = max(1, Int(nextBinStartFrame - absFrame))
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

                globalFrame += Int64(framesRead)
            }

            var rmsBins = [Float](repeating: 0, count: bins)
            for i in 0..<bins where countBins[i] > 0 {
                rmsBins[i] = Float(sqrt(sumSqBins[i] / Double(countBins[i])))
            }

            normalizeEnvelope(&peakBins)
            normalizeEnvelope(&rmsBins)

            return WaveformEnvelope(
                peaks: peakBins,
                rms: rmsBins,
                sampleRate: fmt.sampleRate,
                durationSeconds: Double(globalFrame) / max(1.0, fmt.sampleRate)
            )
        } else {
            // Unknown total frame length (e.g., streaming container without length header):
            // collect chunk summaries and resample into `bins`.
            var chunkPeaks: [Float] = []
            var chunkRMS: [Float] = []
            var totalFramesRead: Int64 = 0

            while true {
                try Task.checkCancellation()
                let framesRead = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
                }
                guard framesRead > 0 else { break }

                for i in 0..<framesRead {
                    let base = i * channels
                    var maxCh: Float = 0
                    for c in 0..<channels {
                        let v = abs(interleaved[base + c])
                        if v > maxCh { maxCh = v }
                    }
                    monoMag[i] = maxCh
                }

                var peak: Float = 0
                var rms: Float = 0
                monoMag.withUnsafeBufferPointer { buf in
                    vDSP_maxmgv(buf.baseAddress!, 1, &peak, vDSP_Length(framesRead))
                    vDSP_rmsqv(buf.baseAddress!, 1, &rms, vDSP_Length(framesRead))
                }
                chunkPeaks.append(peak)
                chunkRMS.append(rms)
                totalFramesRead += Int64(framesRead)
            }

            var peakBins = resampleBins(chunkPeaks, to: bins)
            var rmsBins = resampleBins(chunkRMS, to: bins)
            normalizeEnvelope(&peakBins)
            normalizeEnvelope(&rmsBins)

            return WaveformEnvelope(
                peaks: peakBins,
                rms: rmsBins,
                sampleRate: fmt.sampleRate,
                durationSeconds: Double(totalFramesRead) / max(1.0, fmt.sampleRate)
            )
        }
    }

    private static func normalizeEnvelope(_ values: inout [Float]) {
        guard !values.isEmpty else { return }
        var maxVal: Float = 0
        vDSP_maxv(values, 1, &maxVal, vDSP_Length(values.count))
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
}
