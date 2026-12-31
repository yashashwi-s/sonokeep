import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

/// Focused correctness, chunk-size invariance, multi-rate accuracy, and edge-case tests
/// for the bucket-sliced, SIMD2-hoisted `SpectralWaveformAccumulator`.
final class NeonWaveformPerfTests: XCTestCase {

    private struct DeterministicRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        mutating func nextInt(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
    }

    private func makeInterleavedMultiTone(
        sampleRate: Double,
        seconds: Double,
        channels: Int
    ) -> [Float] {
        let frames = max(1, Int((sampleRate * seconds).rounded()))
        var pcm = [Float](repeating: 0, count: frames * channels)
        let wLow = 2.0 * Double.pi * 65.0 / sampleRate
        let wMid = 2.0 * Double.pi * 880.0 / sampleRate
        let wHigh = 2.0 * Double.pi * 7_500.0 / sampleRate
        for i in 0..<frames {
            let di = Double(i)
            let even = Float(0.35 * sin(wLow * di) + 0.30 * sin(wMid * di) + 0.25 * sin(wHigh * di))
            let odd = Float(0.28 * sin(wLow * 1.4 * di) - 0.32 * sin(wMid * 1.25 * di) + 0.26 * sin(wHigh * 1.15 * di))
            let base = i * channels
            for c in 0..<channels {
                pcm[base + c] = (c & 1 == 0) ? even : odd
            }
        }
        return pcm
    }

    private func makeInterleavedSine(
        frequencyHz: Double,
        sampleRate: Double,
        seconds: Double,
        channels: Int = 2,
        amplitude: Float = 0.5,
        invertOddChannels: Bool = false
    ) -> [Float] {
        let frames = max(1, Int((sampleRate * seconds).rounded()))
        var pcm = [Float](repeating: 0, count: frames * channels)
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        for i in 0..<frames {
            let s = amplitude * Float(sin(step * Double(i)))
            let base = i * channels
            for c in 0..<channels {
                pcm[base + c] = (invertOddChannels && (c & 1 == 1)) ? -s : s
            }
        }
        return pcm
    }

    private func consume(
        pcm: [Float],
        sampleRate: Double,
        channels: Int,
        targetBuckets: Int,
        totalKnownFrames: Int64?,
        chunkSizes: [Int]
    ) -> [SpectralWaveformBin] {
        let totalFrames = pcm.count / channels
        var acc = SpectralWaveformAccumulator(
            sampleRate: sampleRate,
            channels: channels,
            targetBuckets: targetBuckets,
            totalKnownFrames: totalKnownFrames
        )
        pcm.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var cursor = 0
            var idx = 0
            while cursor < totalFrames {
                let req = chunkSizes[idx % chunkSizes.count]
                idx += 1
                let count = min(req, totalFrames - cursor)
                let slice = UnsafeBufferPointer(start: base.advanced(by: cursor * channels), count: count * channels)
                acc.consumeInterleaved(slice, frameCount: count)
                cursor += count
            }
        }
        return acc.finalize()
    }

    private func assertBinsEquivalent(
        _ lhs: [SpectralWaveformBin],
        _ rhs: [SpectralWaveformBin],
        tolerance: Float = 1e-6,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(lhs.count, rhs.count, "Bin count mismatch", file: file, line: line)
        for i in 0..<min(lhs.count, rhs.count) {
            XCTAssertEqual(lhs[i].lowPower, rhs[i].lowPower, accuracy: tolerance, "lowPower mismatch at bin \(i)", file: file, line: line)
            XCTAssertEqual(lhs[i].midPower, rhs[i].midPower, accuracy: tolerance, "midPower mismatch at bin \(i)", file: file, line: line)
            XCTAssertEqual(lhs[i].highPower, rhs[i].highPower, accuracy: tolerance, "highPower mismatch at bin \(i)", file: file, line: line)
            XCTAssertEqual(lhs[i].isSilent, rhs[i].isSilent, "isSilent mismatch at bin \(i)", file: file, line: line)
        }
    }

    // MARK: - 1. Chunk-Size Invariance

    func testChunkSizeInvarianceFixedAndStreamingAcrossChannelLayouts() {
        var rng = DeterministicRNG(state: 0x5011_0EED_2026)
        let randomChunks = (0..<64).map { _ in rng.nextInt(in: 1...3_072) }

        for channels in [1, 2, 3, 6] {
            let sr = 48_000.0
            let pcm = makeInterleavedMultiTone(sampleRate: sr, seconds: 1.0, channels: channels)
            let totalFrames = pcm.count / channels

            // Fixed-length: single-shot vs 8192-frame chunks vs random chunks
            let fixedSingle = consume(
                pcm: pcm, sampleRate: sr, channels: channels,
                targetBuckets: 256, totalKnownFrames: Int64(totalFrames), chunkSizes: [totalFrames]
            )
            let fixed8k = consume(
                pcm: pcm, sampleRate: sr, channels: channels,
                targetBuckets: 256, totalKnownFrames: Int64(totalFrames), chunkSizes: [8_192]
            )
            let fixedRandom = consume(
                pcm: pcm, sampleRate: sr, channels: channels,
                targetBuckets: 256, totalKnownFrames: Int64(totalFrames), chunkSizes: randomChunks
            )
            assertBinsEquivalent(fixedSingle, fixed8k, tolerance: 1e-6)
            assertBinsEquivalent(fixedSingle, fixedRandom, tolerance: 1e-6)

            // Streaming (unknown length): single-shot vs random chunks (including compactions)
            let streamSingle = consume(
                pcm: pcm, sampleRate: sr, channels: channels,
                targetBuckets: 32, totalKnownFrames: nil, chunkSizes: [totalFrames]
            )
            let streamRandom = consume(
                pcm: pcm, sampleRate: sr, channels: channels,
                targetBuckets: 32, totalKnownFrames: nil, chunkSizes: randomChunks
            )
            assertBinsEquivalent(streamSingle, streamRandom, tolerance: 1e-6)
        }
    }

    // MARK: - 2. Multi-Rate Accuracy (44.1 kHz – 384 kHz) & Band Separation

    func testMultiRateBandSeparationAndPassbandPowerAccuracy() {
        let rates: [Double] = [44_100.0, 48_000.0, 96_000.0, 192_000.0, 384_000.0]
        let amplitude: Float = 0.5
        let expectedTonePower: Float = 0.5 * amplitude * amplitude // 0.125

        for rate in rates {
            let seconds = 0.5
            let totalFrames = Int64((rate * seconds).rounded())

            // Low band (55 Hz < 160 Hz)
            let lowPCM = makeInterleavedSine(frequencyHz: 55.0, sampleRate: rate, seconds: seconds, amplitude: amplitude)
            let lowBins = consume(
                pcm: lowPCM, sampleRate: rate, channels: 2,
                targetBuckets: 16, totalKnownFrames: totalFrames, chunkSizes: [4_096]
            )
            let steadyLow = lowBins[10]
            XCTAssertGreaterThan(steadyLow.normalizedWeights.low, 0.90, "55 Hz must dominate Low band at \(rate) Hz")
            XCTAssertEqual(steadyLow.lowPower, expectedTonePower, accuracy: 0.015, "Low passband power accuracy at \(rate) Hz")

            // Mid band (800 Hz in 160..2500 Hz)
            let midPCM = makeInterleavedSine(frequencyHz: 800.0, sampleRate: rate, seconds: seconds, amplitude: amplitude)
            let midBins = consume(
                pcm: midPCM, sampleRate: rate, channels: 2,
                targetBuckets: 16, totalKnownFrames: totalFrames, chunkSizes: [4_096]
            )
            let steadyMid = midBins[10]
            XCTAssertGreaterThan(steadyMid.normalizedWeights.mid, 0.90, "800 Hz must dominate Mid band at \(rate) Hz")
            XCTAssertEqual(steadyMid.midPower, expectedTonePower, accuracy: 0.015, "Mid passband power accuracy at \(rate) Hz")

            // High band (8,500 Hz > 2,500 Hz)
            let highPCM = makeInterleavedSine(frequencyHz: 8_500.0, sampleRate: rate, seconds: seconds, amplitude: amplitude)
            let highBins = consume(
                pcm: highPCM, sampleRate: rate, channels: 2,
                targetBuckets: 16, totalKnownFrames: totalFrames, chunkSizes: [4_096]
            )
            let steadyHigh = highBins[10]
            XCTAssertGreaterThan(steadyHigh.normalizedWeights.high, 0.90, "8.5 kHz must dominate High band at \(rate) Hz")
            XCTAssertEqual(steadyHigh.highPower, expectedTonePower, accuracy: 0.015, "High passband power accuracy at \(rate) Hz")
        }
    }

    func testStereoAsymmetricAndPhaseInvertedChannelIndependence() {
        let sr = 96_000.0
        let seconds = 0.5
        let frames = Int((sr * seconds).rounded())

        // Left = pure 60 Hz bass, Right = pure 8 kHz treble
        var asym = [Float](repeating: 0, count: frames * 2)
        let wLow = 2.0 * Double.pi * 60.0 / sr
        let wHigh = 2.0 * Double.pi * 8_000.0 / sr
        for i in 0..<frames {
            asym[i * 2] = 0.6 * Float(sin(wLow * Double(i)))
            asym[i * 2 + 1] = 0.6 * Float(sin(wHigh * Double(i)))
        }
        let bins = consume(
            pcm: asym, sampleRate: sr, channels: 2,
            targetBuckets: 16, totalKnownFrames: Int64(frames), chunkSizes: [2_048]
        )
        let mid = bins[10]
        XCTAssertGreaterThan(mid.normalizedWeights.low, 0.42, "Left-channel bass must preserve ~50% energy")
        XCTAssertGreaterThan(mid.normalizedWeights.high, 0.42, "Right-channel treble must preserve ~50% energy")
        XCTAssertLessThan(mid.normalizedWeights.mid, 0.10, "Mid band must remain low on pure bass+treble split")

        // Phase-inverted stereo bass must never cancel
        let inv = makeInterleavedSine(frequencyHz: 60.0, sampleRate: sr, seconds: seconds, amplitude: 0.6, invertOddChannels: true)
        let invBins = consume(
            pcm: inv, sampleRate: sr, channels: 2,
            targetBuckets: 16, totalKnownFrames: Int64(frames), chunkSizes: [2_048]
        )
        XCTAssertFalse(invBins[10].isSilent)
        XCTAssertGreaterThan(invBins[10].normalizedWeights.low, 0.90)
    }

    // MARK: - 3. Silent & Edge Inputs

    func testSilentShortTrackOverflowAndCorruptedSampleResilience() {
        let sr = 48_000.0

        // 1. Pure silence (fixed and streaming)
        let zeros = [Float](repeating: 0, count: 48_000)
        let fixedSil = consume(
            pcm: zeros, sampleRate: sr, channels: 2,
            targetBuckets: 64, totalKnownFrames: 24_000, chunkSizes: [4_096]
        )
        XCTAssertEqual(fixedSil.count, 64)
        XCTAssertTrue(fixedSil.allSatisfy(\.isSilent))

        let streamSil = consume(
            pcm: zeros, sampleRate: sr, channels: 2,
            targetBuckets: 64, totalKnownFrames: nil, chunkSizes: [4_096]
        )
        XCTAssertEqual(streamSil.count, 64)
        XCTAssertTrue(streamSil.allSatisfy(\.isSilent))

        // 2. Empty consumption returns exact silent bins
        var emptyFixed = SpectralWaveformAccumulator(sampleRate: sr, channels: 2, targetBuckets: 12, totalKnownFrames: 1_000)
        XCTAssertEqual(emptyFixed.finalize(), Array(repeating: .silent, count: 12))
        var emptyStream = SpectralWaveformAccumulator(sampleRate: sr, channels: 2, targetBuckets: 12, totalKnownFrames: nil)
        XCTAssertEqual(emptyStream.finalize(), Array(repeating: .silent, count: 12))

        // 3. Very short track (totalFrames < targetBuckets)
        let shortPCM = makeInterleavedMultiTone(sampleRate: sr, seconds: 17.0 / sr, channels: 2)
        let shortSingle = consume(
            pcm: shortPCM, sampleRate: sr, channels: 2,
            targetBuckets: 1_536, totalKnownFrames: 17, chunkSizes: [17]
        )
        let shortSplit = consume(
            pcm: shortPCM, sampleRate: sr, channels: 2,
            targetBuckets: 1_536, totalKnownFrames: 17, chunkSizes: [3, 5, 9]
        )
        XCTAssertEqual(shortSingle.count, 1_536)
        assertBinsEquivalent(shortSingle, shortSplit, tolerance: 1e-6)

        // 4. Overflow frames beyond totalKnownFrames clamp safely into final bucket
        let extraPCM = makeInterleavedSine(frequencyHz: 1_000.0, sampleRate: sr, seconds: 0.25, channels: 2)
        let overflowBins = consume(
            pcm: extraPCM, sampleRate: sr, channels: 2,
            targetBuckets: 16, totalKnownFrames: 4_000, chunkSizes: [2_048]
        )
        XCTAssertEqual(overflowBins.count, 16)
        XCTAssertFalse(overflowBins[15].isSilent)
        XCTAssertTrue(overflowBins.allSatisfy { $0.lowPower.isFinite && $0.midPower.isFinite && $0.highPower.isFinite })

        // 5. NaN / +/-Infinity mid-stream sanitization across stereo, mono, and strided paths
        for ch in [1, 2, 3] {
            var corrupted = makeInterleavedSine(frequencyHz: 1_000.0, sampleRate: sr, seconds: 0.25, channels: ch)
            corrupted[100 * ch] = .nan
            corrupted[600 * ch + (ch > 1 ? 1 : 0)] = .infinity
            corrupted[1_200 * ch] = -.infinity

            let cleanBins = consume(
                pcm: corrupted, sampleRate: sr, channels: ch,
                targetBuckets: 16, totalKnownFrames: Int64(corrupted.count / ch), chunkSizes: [1_024]
            )
            XCTAssertEqual(cleanBins.count, 16)
            XCTAssertTrue(
                cleanBins.allSatisfy { $0.lowPower.isFinite && $0.midPower.isFinite && $0.highPower.isFinite },
                "NaN/Inf samples must never poison filter state for \(ch)-channel input"
            )
            XCTAssertGreaterThan(cleanBins[12].normalizedWeights.mid, 0.85, "Filter must recover cleanly after NaN/Inf")
        }

        // 6. Impulse followed by long silence tail settles cleanly with no NaN/Inf
        var tail = [Float](repeating: 0, count: Int(sr * 1.5) * 2)
        tail[0] = 1.0
        tail[1] = -1.0
        let tailBins = consume(
            pcm: tail, sampleRate: sr, channels: 2,
            targetBuckets: 32, totalKnownFrames: Int64(tail.count / 2), chunkSizes: [4_096]
        )
        XCTAssertTrue(tailBins.allSatisfy { $0.lowPower.isFinite && $0.midPower.isFinite && $0.highPower.isFinite })
        XCTAssertTrue(tailBins[31].isSilent, "Long silence tail must decay cleanly below silence floor")
    }
}
