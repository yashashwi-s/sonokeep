import Foundation
import SonoKeepCore

/// Comprehensive mastering & dynamics inspection report for one audio track.
public struct MasteringDynamicsReport: Codable, Sendable, Hashable {
    public let sampleRateHz: Double
    public let channelCount: Int
    public let durationSeconds: Double
    /// Sample peak level in dBFS (`<= 0.0`).
    public let samplePeakDbFS: Double
    /// 4× oversampled inter-sample True Peak level in dBTP (can exceed `0.0 dBTP` on hot brickwalled masters).
    public let truePeakDbTP: Double
    /// ITU-R BS.1770-4 gated integrated loudness in LUFS.
    public let integratedLUFS: Double
    /// EBU Tech 3342 Loudness Range (LRA, 95th minus 10th percentile of gated 3-second short-term blocks) in LU.
    public let loudnessRangeLU: Double
    /// Peak-to-RMS crest factor in dB.
    public let crestFactorDb: Double
    /// Measured DC offset per channel (`0.0` is ideal; `> 0.01` indicates analog transfer DC bias).
    public let dcOffsetLeft: Double
    public let dcOffsetRight: Double
    /// Count of samples hitting full-scale clipping (`|x| >= 0.9999`).
    public let clippedSampleCount: Int
    /// Stereo phase correlation (`-1.0` = out of phase, `0.0` = uncorrelated/wide, `+1.0` = mono/in-phase).
    public let stereoPhaseCorrelation: Double
    /// Short-term loudness timeline in LUFS for sparkline plotting.
    public let shortTermLUFSHistogram: [Double]

    public var hasInterSampleOvers: Bool {
        truePeakDbTP > 0.05
    }

    public var hasDCOffsetWarning: Bool {
        max(abs(dcOffsetLeft), abs(dcOffsetRight)) > 0.005
    }

    public var phaseSummary: String {
        if stereoPhaseCorrelation >= 0.98 { return String(localized: "Mono / Identical") }
        if stereoPhaseCorrelation >= 0.35 { return String(localized: "Healthy Stereo") }
        if stereoPhaseCorrelation >= 0.0 { return String(localized: "Wide Stereo") }
        return String(localized: "Phase Inverted / Out of Phase")
    }

    public init(
        sampleRateHz: Double,
        channelCount: Int,
        durationSeconds: Double,
        samplePeakDbFS: Double,
        truePeakDbTP: Double,
        integratedLUFS: Double,
        loudnessRangeLU: Double,
        crestFactorDb: Double,
        dcOffsetLeft: Double,
        dcOffsetRight: Double,
        clippedSampleCount: Int,
        stereoPhaseCorrelation: Double,
        shortTermLUFSHistogram: [Double]
    ) {
        self.sampleRateHz = sampleRateHz
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.samplePeakDbFS = samplePeakDbFS
        self.truePeakDbTP = truePeakDbTP
        self.integratedLUFS = integratedLUFS
        self.loudnessRangeLU = loudnessRangeLU
        self.crestFactorDb = crestFactorDb
        self.dcOffsetLeft = dcOffsetLeft
        self.dcOffsetRight = dcOffsetRight
        self.clippedSampleCount = clippedSampleCount
        self.stereoPhaseCorrelation = stereoPhaseCorrelation
        self.shortTermLUFSHistogram = shortTermLUFSHistogram
    }
}

/// Computes studio-grade mastering metrics off-thread by routing directly through
/// `MasterFingerprintAnalyzer` (one canonical ITU-R BS.1770-4 / EBU Tech 3342 / 4× polyphase True Peak truth),
/// supporting every format in `AudioDecoderFactory` with constant memory and no duration cap.
public enum MasteringDynamicsAnalyzer {

    /// Analyzes an audio file on disk (streaming in 65,536-frame chunks across all supported formats, with no duration cap).
    public static func analyze(url: URL) throws -> MasteringDynamicsReport {
        let detailed = try MasterFingerprintAnalyzer.analyzeDetailedSync(url: url)
        return report(from: detailed)
    }

    /// Pure DSP analysis over stereo float PCM arrays (directly unit-testable),
    /// routed through `MasterFingerprintAnalyzer` so Inspector LUFS agrees with `BroadcastLoudnessDetector`.
    public static func analyzePCM(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        channelCount: Int = 2
    ) -> MasteringDynamicsReport {
        let n = min(left.count, right.count)
        let sr = max(8_000.0, sampleRate)
        let ch = max(1, channelCount)
        guard n > 0 else {
            return emptyReport(sampleRate: sr, channels: ch)
        }

        let chunkFrames = MasterFingerprintAnalyzer.streamingChunkFrames
        let effectiveChannels = ch == 1 ? 1 : 2
        var interleavedChunk = [Float](repeating: 0, count: min(n, chunkFrames) * effectiveChannels)

        let detailed = MasterFingerprintAnalyzer.analyzeDetailedStreaming(
            sampleRate: sr,
            channels: effectiveChannels
        ) { consume in
            var offset = 0
            while offset < n {
                let count = min(chunkFrames, n - offset)
                if effectiveChannels == 1 {
                    for i in 0..<count {
                        interleavedChunk[i] = left[offset + i]
                    }
                } else {
                    for i in 0..<count {
                        let base = i * 2
                        interleavedChunk[base] = left[offset + i]
                        interleavedChunk[base + 1] = right[offset + i]
                    }
                }
                interleavedChunk.withUnsafeBufferPointer { buf in
                    let valid = UnsafeBufferPointer(start: buf.baseAddress, count: count * effectiveChannels)
                    consume(valid, count)
                }
                offset += count
            }
        }

        let baseReport = report(from: detailed)
        if ch == baseReport.channelCount {
            return baseReport
        }
        return MasteringDynamicsReport(
            sampleRateHz: baseReport.sampleRateHz,
            channelCount: ch,
            durationSeconds: baseReport.durationSeconds,
            samplePeakDbFS: baseReport.samplePeakDbFS,
            truePeakDbTP: baseReport.truePeakDbTP,
            integratedLUFS: baseReport.integratedLUFS,
            loudnessRangeLU: baseReport.loudnessRangeLU,
            crestFactorDb: baseReport.crestFactorDb,
            dcOffsetLeft: baseReport.dcOffsetLeft,
            dcOffsetRight: baseReport.dcOffsetRight,
            clippedSampleCount: baseReport.clippedSampleCount,
            stereoPhaseCorrelation: baseReport.stereoPhaseCorrelation,
            shortTermLUFSHistogram: baseReport.shortTermLUFSHistogram
        )
    }

    /// Adapts an already-computed `MasterFingerprint` into a `MasteringDynamicsReport`.
    public static func report(
        from fingerprint: MasterFingerprint,
        dcOffsetLeft: Double? = nil,
        dcOffsetRight: Double? = nil,
        clippedSampleCount: Int? = nil
    ) -> MasteringDynamicsReport {
        let histogram = downsample(fingerprint.shortTermLUFSTimeline.map(Double.init), maxPoints: 120)
        return MasteringDynamicsReport(
            sampleRateHz: fingerprint.sampleRate,
            channelCount: fingerprint.channels,
            durationSeconds: fingerprint.durationSeconds,
            samplePeakDbFS: fingerprint.samplePeakDBFS,
            truePeakDbTP: fingerprint.truePeakDBTP,
            integratedLUFS: fingerprint.integratedLUFS,
            loudnessRangeLU: fingerprint.loudnessRangeLU,
            crestFactorDb: fingerprint.crestFactorDB,
            dcOffsetLeft: dcOffsetLeft ?? fingerprint.dcOffset,
            dcOffsetRight: dcOffsetRight ?? fingerprint.dcOffset,
            clippedSampleCount: clippedSampleCount ?? fingerprint.clippedRunCount,
            stereoPhaseCorrelation: fingerprint.stereoCorrelation,
            shortTermLUFSHistogram: histogram
        )
    }

    private static func report(from detailed: MasterFingerprintAnalyzer.DetailedResult) -> MasteringDynamicsReport {
        report(
            from: detailed.fingerprint,
            dcOffsetLeft: detailed.dcOffsetLeft,
            dcOffsetRight: detailed.dcOffsetRight,
            clippedSampleCount: detailed.clippedSampleCount
        )
    }

    private static func downsample(_ values: [Double], maxPoints: Int) -> [Double] {
        guard values.count > maxPoints, maxPoints > 0 else { return values }
        let step = Double(values.count) / Double(maxPoints)
        return (0..<maxPoints).map { i in
            let s = Int(Double(i) * step)
            let e = max(s + 1, min(values.count, Int(Double(i + 1) * step)))
            var sum = 0.0
            for idx in s..<e { sum += values[idx] }
            return sum / Double(e - s)
        }
    }

    private static func emptyReport(sampleRate: Double, channels: Int) -> MasteringDynamicsReport {
        MasteringDynamicsReport(
            sampleRateHz: sampleRate,
            channelCount: channels,
            durationSeconds: 0,
            samplePeakDbFS: -120,
            truePeakDbTP: -120,
            integratedLUFS: -70,
            loudnessRangeLU: 0,
            crestFactorDb: 0,
            dcOffsetLeft: 0,
            dcOffsetRight: 0,
            clippedSampleCount: 0,
            stereoPhaseCorrelation: 1.0,
            shortTermLUFSHistogram: []
        )
    }
}
