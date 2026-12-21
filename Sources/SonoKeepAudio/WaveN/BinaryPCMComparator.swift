import Accelerate
import CryptoKit
import Foundation
import SonoKeepCore

/// Result of a canonical binary PCM verification between two audio files or decoded PCM streams.
public struct BinaryPCMCompareResult: Sendable, Hashable {
    public let isBitExact: Bool
    public let comparedFrames: Int
    public let differingSamples: Int
    public let maxSampleDelta: Double
    public let maxDeltaDB: Double
    public let offsetFrames: Int
    public let pcmSHA256A: String
    public let pcmSHA256B: String
    public let sampleRateA: Double
    public let sampleRateB: Double
    public let channelsA: Int
    public let channelsB: Int
    public let formatMismatchReason: String?

    public init(
        isBitExact: Bool,
        comparedFrames: Int,
        differingSamples: Int,
        maxSampleDelta: Double,
        maxDeltaDB: Double,
        offsetFrames: Int,
        pcmSHA256A: String,
        pcmSHA256B: String,
        sampleRateA: Double,
        sampleRateB: Double,
        channelsA: Int,
        channelsB: Int,
        formatMismatchReason: String?
    ) {
        self.isBitExact = isBitExact
        self.comparedFrames = comparedFrames
        self.differingSamples = differingSamples
        self.maxSampleDelta = maxSampleDelta
        self.maxDeltaDB = maxDeltaDB
        self.offsetFrames = offsetFrames
        self.pcmSHA256A = pcmSHA256A
        self.pcmSHA256B = pcmSHA256B
        self.sampleRateA = sampleRateA
        self.sampleRateB = sampleRateB
        self.channelsA = channelsA
        self.channelsB = channelsB
        self.formatMismatchReason = formatMismatchReason
    }
}

/// Cross-platform (macOS + iOS) bit-exact PCM comparator with SHA-256 stream fingerprinting
/// and optional FFT cross-correlation integer sample-lag alignment.
public enum BinaryPCMComparator {
    /// 24-bit Float32 sample equality tolerance (`~ -120 dBFS`, safely above 24-bit LSB `1.19e-7`).
    public static let sampleTolerance: Double = 1e-6

    private static let decodeChunkFrames: Int = 32_768
    private static let maxFFTCorrelationSize: Int = 262_144
    private static let floorDeltaDB: Double = -200.0

    /// Decodes `urlA` and `urlB` via `AudioDecoderFactory` (works on both macOS and iOS),
    /// computes canonical Float32 stereo SHA-256 hashes, optionally recovers integer sample offset
    /// via cross-correlation, and counts exact sample differences.
    public static func compare(
        urlA: URL,
        urlB: URL,
        alignOffset: Bool = true,
        maxFramesToCompare: Int = 48_000 * 600
    ) async throws -> BinaryPCMCompareResult {
        let clampedLimit = max(1, maxFramesToCompare)
        let work = Task.detached(priority: .utility) {
            try compareSync(
                urlA: urlA,
                urlB: urlB,
                alignOffset: alignOffset,
                maxFramesToCompare: clampedLimit
            )
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Direct in-memory comparison over stereo Float32 streams (reusable in unit tests without disk I/O).
    public static func comparePCM(
        leftA: [Float],
        rightA: [Float],
        sampleRateA: Double,
        channelsA: Int,
        leftB: [Float],
        rightB: [Float],
        sampleRateB: Double,
        channelsB: Int,
        alignOffset: Bool = true
    ) -> BinaryPCMCompareResult {
        let countA = min(leftA.count, rightA.count)
        let countB = min(leftB.count, rightB.count)
        let hashA = canonicalStereoSHA256(left: leftA, right: rightA, frameCount: countA)
        let hashB = canonicalStereoSHA256(left: leftB, right: rightB, frameCount: countB)

        return evaluateDecodedStreams(
            leftA: leftA,
            rightA: rightA,
            frameCountA: countA,
            sampleRateA: sampleRateA,
            channelsA: channelsA,
            hashA: hashA,
            leftB: leftB,
            rightB: rightB,
            frameCountB: countB,
            sampleRateB: sampleRateB,
            channelsB: channelsB,
            hashB: hashB,
            alignOffset: alignOffset
        )
    }

    // MARK: - Synchronous Decode & Analysis

    private struct DecodedStereoStream {
        let left: [Float]
        let right: [Float]
        let sampleRate: Double
        let channels: Int
        let sha256Hex: String
    }

    private static func compareSync(
        urlA: URL,
        urlB: URL,
        alignOffset: Bool,
        maxFramesToCompare: Int
    ) throws -> BinaryPCMCompareResult {
        try Task.checkCancellation()
        let streamA = try decodeCanonicalStereo(url: urlA, maxFrames: maxFramesToCompare)
        try Task.checkCancellation()
        let streamB = try decodeCanonicalStereo(url: urlB, maxFrames: maxFramesToCompare)
        try Task.checkCancellation()

        return evaluateDecodedStreams(
            leftA: streamA.left,
            rightA: streamA.right,
            frameCountA: streamA.left.count,
            sampleRateA: streamA.sampleRate,
            channelsA: streamA.channels,
            hashA: streamA.sha256Hex,
            leftB: streamB.left,
            rightB: streamB.right,
            frameCountB: streamB.left.count,
            sampleRateB: streamB.sampleRate,
            channelsB: streamB.channels,
            hashB: streamB.sha256Hex,
            alignOffset: alignOffset
        )
    }

    private static func decodeCanonicalStereo(
        url: URL,
        maxFrames: Int
    ) throws -> DecodedStereoStream {
        let decoder = try AudioDecoderFactory.open(
            url: url,
            preferDoP: false,
            decimationFactor: .factor16
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let sampleRate = fmt.sampleRate > 0 ? fmt.sampleRate : 44_100.0
        let channels = max(1, fmt.channels)

        let reserveHint = fmt.totalFrames > 0
            ? min(maxFrames, Int(min(fmt.totalFrames, Int64(maxFrames))))
            : min(maxFrames, 65_536)

        var left: [Float] = []
        var right: [Float] = []
        left.reserveCapacity(reserveHint)
        right.reserveCapacity(reserveHint)

        var interleaved = [Float](repeating: 0.0, count: decodeChunkFrames * channels)
        var chunkL = [Float](repeating: 0.0, count: decodeChunkFrames)
        var chunkR = [Float](repeating: 0.0, count: decodeChunkFrames)
        var canonicalHashWords = [UInt32](repeating: 0, count: decodeChunkFrames * 2)
        var hasher = SHA256()

        var framesDecoded = 0
        while framesDecoded < maxFrames {
            try Task.checkCancellation()
            let request = min(decodeChunkFrames, maxFrames - framesDecoded)
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: request)
            }
            guard read > 0 else { break }

            chunkL.withUnsafeMutableBufferPointer { lBuf in
                chunkR.withUnsafeMutableBufferPointer { rBuf in
                    StreamingStereoResampler.deinterleaveToStereo(
                        interleaved: interleaved,
                        channels: channels,
                        frames: read,
                        isDoP: false,
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!
                    )
                }
            }

            for i in 0..<read {
                let l = canonicalFloat(chunkL[i])
                let r = canonicalFloat(chunkR[i])
                left.append(l)
                right.append(r)
                canonicalHashWords[i * 2] = l.bitPattern.littleEndian
                canonicalHashWords[i * 2 + 1] = r.bitPattern.littleEndian
            }
            canonicalHashWords.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: read * 2 * MemoryLayout<UInt32>.size))
            }

            framesDecoded += read
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return DecodedStereoStream(
            left: left,
            right: right,
            sampleRate: sampleRate,
            channels: channels,
            sha256Hex: hex
        )
    }

    @inline(__always)
    private static func canonicalFloat(_ value: Float) -> Float {
        if !value.isFinite || value == 0.0 {
            return 0.0
        }
        return value
    }

    private static func canonicalStereoSHA256(
        left: [Float],
        right: [Float],
        frameCount: Int
    ) -> String {
        var hasher = SHA256()
        let blockSize = 16_384
        var words = [UInt32](repeating: 0, count: blockSize * 2)
        var offset = 0
        while offset < frameCount {
            let count = min(blockSize, frameCount - offset)
            for i in 0..<count {
                let l = canonicalFloat(left[offset + i])
                let r = canonicalFloat(right[offset + i])
                words[i * 2] = l.bitPattern.littleEndian
                words[i * 2 + 1] = r.bitPattern.littleEndian
            }
            words.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count * 2 * MemoryLayout<UInt32>.size))
            }
            offset += count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func evaluateDecodedStreams(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        sampleRateA: Double,
        channelsA: Int,
        hashA: String,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        sampleRateB: Double,
        channelsB: Int,
        hashB: String,
        alignOffset: Bool
    ) -> BinaryPCMCompareResult {
        // 1. Validate format compatibility
        if abs(sampleRateA - sampleRateB) >= 1.0 {
            let reason = String(format: "Sample rate mismatch (%.0f Hz vs %.0f Hz)", sampleRateA, sampleRateB)
            return BinaryPCMCompareResult(
                isBitExact: false,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: hashA,
                pcmSHA256B: hashB,
                sampleRateA: sampleRateA,
                sampleRateB: sampleRateB,
                channelsA: channelsA,
                channelsB: channelsB,
                formatMismatchReason: reason
            )
        }

        if channelsA != channelsB {
            let reason = "Channel count mismatch (\(channelsA)ch vs \(channelsB)ch)"
            return BinaryPCMCompareResult(
                isBitExact: false,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: hashA,
                pcmSHA256B: hashB,
                sampleRateA: sampleRateA,
                sampleRateB: sampleRateB,
                channelsA: channelsA,
                channelsB: channelsB,
                formatMismatchReason: reason
            )
        }

        guard frameCountA > 0, frameCountB > 0 else {
            let bothEmpty = frameCountA == 0 && frameCountB == 0
            return BinaryPCMCompareResult(
                isBitExact: bothEmpty,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: hashA,
                pcmSHA256B: hashB,
                sampleRateA: sampleRateA,
                sampleRateB: sampleRateB,
                channelsA: channelsA,
                channelsB: channelsB,
                formatMismatchReason: bothEmpty ? nil : "Empty audio stream"
            )
        }

        // 2. Fast-path exact hash match (zero correlation overhead on bit-identical files)
        if frameCountA == frameCountB && hashA == hashB {
            return BinaryPCMCompareResult(
                isBitExact: true,
                comparedFrames: frameCountA,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: hashA,
                pcmSHA256B: hashB,
                sampleRateA: sampleRateA,
                sampleRateB: sampleRateB,
                channelsA: channelsA,
                channelsB: channelsB,
                formatMismatchReason: nil
            )
        }

        let isMonoComparison = (channelsA == 1 && channelsB == 1)

        // 3. Determine integer sample offset (B[i + offset] aligns with A[i])
        let chosenOffset: Int
        if alignOffset {
            chosenOffset = estimateBestIntegerOffset(
                leftA: leftA,
                rightA: rightA,
                frameCountA: frameCountA,
                leftB: leftB,
                rightB: rightB,
                frameCountB: frameCountB,
                isMono: isMonoComparison
            )
        } else {
            chosenOffset = 0
        }

        // 4. Exact sample-by-sample comparison across the aligned overlap
        let stats = compareAtOffset(
            leftA: leftA,
            rightA: rightA,
            frameCountA: frameCountA,
            leftB: leftB,
            rightB: rightB,
            frameCountB: frameCountB,
            offset: chosenOffset,
            isMono: isMonoComparison
        )

        let maxDeltaDB: Double = stats.maxDelta > 1e-10
            ? max(floorDeltaDB, 20.0 * log10(stats.maxDelta))
            : floorDeltaDB

        let lengthsAcceptable = alignOffset ? (chosenOffset != 0 || frameCountA == frameCountB) : (frameCountA == frameCountB)
        let isBitExact = stats.comparedFrames > 0 && stats.differingSamples == 0 && lengthsAcceptable

        return BinaryPCMCompareResult(
            isBitExact: isBitExact,
            comparedFrames: stats.comparedFrames,
            differingSamples: stats.differingSamples,
            maxSampleDelta: stats.maxDelta,
            maxDeltaDB: maxDeltaDB,
            offsetFrames: chosenOffset,
            pcmSHA256A: hashA,
            pcmSHA256B: hashB,
            sampleRateA: sampleRateA,
            sampleRateB: sampleRateB,
            channelsA: channelsA,
            channelsB: channelsB,
            formatMismatchReason: nil
        )
    }

    // MARK: - Sample Comparison & FFT Cross-Correlation Alignment

    private struct OffsetComparisonStats {
        let comparedFrames: Int
        let differingSamples: Int
        let maxDelta: Double
        let mse: Double
    }

    private static func compareAtOffset(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        offset: Int,
        isMono: Bool,
        maxFramesCap: Int? = nil
    ) -> OffsetComparisonStats {
        let startA = max(0, -offset)
        let startB = max(0, offset)
        let available = min(frameCountA - startA, frameCountB - startB)
        guard available > 0 else {
            return OffsetComparisonStats(comparedFrames: 0, differingSamples: 0, maxDelta: 0.0, mse: Double.infinity)
        }
        let count = maxFramesCap.map { min(available, $0) } ?? available

        var differing = 0
        var maxDelta = 0.0
        var sumSq = 0.0

        if isMono {
            for i in 0..<count {
                let d = abs(Double(leftA[startA + i]) - Double(leftB[startB + i]))
                if d > sampleTolerance { differing += 1 }
                if d > maxDelta { maxDelta = d }
                sumSq += d * d
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                differingSamples: differing,
                maxDelta: maxDelta,
                mse: sumSq / Double(count)
            )
        } else {
            for i in 0..<count {
                let dL = abs(Double(leftA[startA + i]) - Double(leftB[startB + i]))
                let dR = abs(Double(rightA[startA + i]) - Double(rightB[startB + i]))
                if dL > sampleTolerance { differing += 1 }
                if dR > sampleTolerance { differing += 1 }
                if dL > maxDelta { maxDelta = dL }
                if dR > maxDelta { maxDelta = dR }
                sumSq += dL * dL + dR * dR
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                differingSamples: differing,
                maxDelta: maxDelta,
                mse: sumSq / Double(count * 2)
            )
        }
    }

    private static func firstActiveFrame(
        left: [Float],
        right: [Float],
        frameCount: Int,
        threshold: Float = 1e-5
    ) -> Int? {
        for i in 0..<frameCount {
            if abs(left[i]) > threshold || abs(right[i]) > threshold {
                return i
            }
        }
        return nil
    }

    private static func estimateBestIntegerOffset(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        isMono: Bool
    ) -> Int {
        // Baseline evaluation at offset 0
        let minRequiredOverlap = max(1, min(frameCountA, frameCountB) / 4)
        let evalCap = min(max(frameCountA, frameCountB), 131_072)
        let stats0 = compareAtOffset(
            leftA: leftA,
            rightA: rightA,
            frameCountA: frameCountA,
            leftB: leftB,
            rightB: rightB,
            frameCountB: frameCountB,
            offset: 0,
            isMono: isMono,
            maxFramesCap: evalCap
        )

        var candidates: [Int] = [0]
        var seen: Set<Int> = [0]
        func addCandidate(_ lag: Int) {
            if !seen.contains(lag) {
                seen.insert(lag)
                candidates.append(lag)
            }
        }

        // 1. Onset-based coarse offset catches arbitrarily large leading-silence shifts
        let onsetA = firstActiveFrame(left: leftA, right: rightA, frameCount: frameCountA)
        let onsetB = firstActiveFrame(left: leftB, right: rightB, frameCount: frameCountB)
        var coarseOffset = 0
        if let oA = onsetA, let oB = onsetB {
            coarseOffset = oB - oA
            addCandidate(coarseOffset)
        }

        // 2. Zero-padded FFT cross-correlation around origin (recovers exact lag for short & standard clips)
        let windowLenA = min(frameCountA, maxFFTCorrelationSize / 2)
        let windowLenB = min(frameCountB, maxFFTCorrelationSize / 2)
        if let fftLag = fftCrossCorrelationLag(
            leftA: leftA,
            rightA: rightA,
            startA: 0,
            lenA: windowLenA,
            leftB: leftB,
            rightB: rightB,
            startB: 0,
            lenB: windowLenB,
            isMono: isMono
        ) {
            addCandidate(fftLag)
        }

        // 3. Onset-centered FFT refinement when coarse onset shift is large
        if let oA = onsetA, let oB = onsetB, abs(coarseOffset) > 1024 {
            let maxWin = maxFFTCorrelationSize / 4
            let winA = min(frameCountA - oA, maxWin)
            let winB = min(frameCountB - oB, maxWin)
            if winA >= 64 && winB >= 64,
               let refinedDelta = fftCrossCorrelationLag(
                   leftA: leftA,
                   rightA: rightA,
                   startA: oA,
                   lenA: winA,
                   leftB: leftB,
                   rightB: rightB,
                   startB: oB,
                   lenB: winB,
                   isMono: isMono
               ) {
                addCandidate(coarseOffset + refinedDelta)
            }
        }

        // 4. Verify each candidate with exact stereo MSE & differing sample count so we never pick a false lag
        var bestOffset = 0
        var bestStats = stats0
        for candidate in candidates where candidate != 0 {
            let startA = max(0, -candidate)
            let startB = max(0, candidate)
            let overlap = min(frameCountA - startA, frameCountB - startB)
            guard overlap >= minRequiredOverlap else { continue }

            let s = compareAtOffset(
                leftA: leftA,
                rightA: rightA,
                frameCountA: frameCountA,
                leftB: leftB,
                rightB: rightB,
                frameCountB: frameCountB,
                offset: candidate,
                isMono: isMono,
                maxFramesCap: evalCap
            )
            // Require a genuine improvement over zero lag (prevents shifting unrelated signals)
            let strictlyBetterDiff = s.differingSamples < bestStats.differingSamples && s.mse < bestStats.mse * 0.5
            let strictlyBetterMSE = s.differingSamples == bestStats.differingSamples && s.mse < bestStats.mse * 0.5
            if strictlyBetterDiff || strictlyBetterMSE {
                bestOffset = candidate
                bestStats = s
            }
        }

        return bestOffset
    }

    /// Computes linear cross-correlation `R[k] = sum_n x[n] * y[n + k]` using zero-padded `vDSP_fft_zrip`
    /// and returns the integer lag `k` maximizing `R[k]` (zero circular aliasing).
    private static func fftCrossCorrelationLag(
        leftA: [Float],
        rightA: [Float],
        startA: Int,
        lenA: Int,
        leftB: [Float],
        rightB: [Float],
        startB: Int,
        lenB: Int,
        isMono: Bool
    ) -> Int? {
        guard lenA >= 16, lenB >= 16 else { return nil }
        let linearLen = lenA + lenB - 1
        var fftN = 64
        while fftN < linearLen && fftN < maxFFTCorrelationSize {
            fftN <<= 1
        }
        // If linearLen exceeds maxFFTCorrelationSize, trim both windows equally so zero-padding stays alias-free
        let effLenA = min(lenA, fftN / 2)
        let effLenB = min(lenB, fftN / 2)
        let halfN = fftN / 2
        let log2n = vDSP_Length(fftN.trailingZeroBitCount)

        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return nil
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var xBuf = [Float](repeating: 0.0, count: fftN)
        var yBuf = [Float](repeating: 0.0, count: fftN)

        var energyA = 0.0
        var energyB = 0.0
        if isMono {
            for i in 0..<effLenA {
                let v = leftA[startA + i]
                xBuf[i] = v
                energyA += Double(v) * Double(v)
            }
            for i in 0..<effLenB {
                let v = leftB[startB + i]
                yBuf[i] = v
                energyB += Double(v) * Double(v)
            }
        } else {
            for i in 0..<effLenA {
                let v = 0.5 * (leftA[startA + i] + rightA[startA + i])
                xBuf[i] = v
                energyA += Double(v) * Double(v)
            }
            for i in 0..<effLenB {
                let v = 0.5 * (leftB[startB + i] + rightB[startB + i])
                yBuf[i] = v
                energyB += Double(v) * Double(v)
            }
            // Fallback to left/right channel for pure anti-phase stereo signals where L + R == 0
            if energyA <= 1e-12 || energyB <= 1e-12 {
                energyA = 0.0
                energyB = 0.0
                for i in 0..<effLenA {
                    let v = leftA[startA + i]
                    xBuf[i] = v
                    energyA += Double(v) * Double(v)
                }
                for i in 0..<effLenB {
                    let v = leftB[startB + i]
                    yBuf[i] = v
                    energyB += Double(v) * Double(v)
                }
            }
            if energyA <= 1e-12 || energyB <= 1e-12 {
                energyA = 0.0
                energyB = 0.0
                for i in 0..<effLenA {
                    let v = rightA[startA + i]
                    xBuf[i] = v
                    energyA += Double(v) * Double(v)
                }
                for i in 0..<effLenB {
                    let v = rightB[startB + i]
                    yBuf[i] = v
                    energyB += Double(v) * Double(v)
                }
            }
        }
        guard energyA > 1e-12, energyB > 1e-12 else { return nil }

        var xReal = [Float](repeating: 0.0, count: halfN)
        var xImag = [Float](repeating: 0.0, count: halfN)
        var yReal = [Float](repeating: 0.0, count: halfN)
        var yImag = [Float](repeating: 0.0, count: halfN)
        var rReal = [Float](repeating: 0.0, count: halfN)
        var rImag = [Float](repeating: 0.0, count: halfN)
        var corr = [Float](repeating: 0.0, count: fftN)

        xBuf.withUnsafeBufferPointer { xPtr in
            xReal.withUnsafeMutableBufferPointer { xr in
                xImag.withUnsafeMutableBufferPointer { xi in
                    var split = DSPSplitComplex(realp: xr.baseAddress!, imagp: xi.baseAddress!)
                    xPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }
        }

        yBuf.withUnsafeBufferPointer { yPtr in
            yReal.withUnsafeMutableBufferPointer { yr in
                yImag.withUnsafeMutableBufferPointer { yi in
                    var split = DSPSplitComplex(realp: yr.baseAddress!, imagp: yi.baseAddress!)
                    yPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                }
            }
        }

        // Packed real-FFT spectrum: bin 0 = DC (real), imag[0] = Nyquist (real), bins 1..<halfN = complex
        // R = conj(X) * Y so IFFT(R)[k] = sum_n x[n] * y[n + k]
        rReal[0] = xReal[0] * yReal[0]
        rImag[0] = xImag[0] * yImag[0]
        for k in 1..<halfN {
            let xr = xReal[k]
            let xi = xImag[k]
            let yr = yReal[k]
            let yi = yImag[k]
            rReal[k] = xr * yr + xi * yi
            rImag[k] = xr * yi - xi * yr
        }

        rReal.withUnsafeMutableBufferPointer { rr in
            rImag.withUnsafeMutableBufferPointer { ri in
                corr.withUnsafeMutableBufferPointer { outPtr in
                    var split = DSPSplitComplex(realp: rr.baseAddress!, imagp: ri.baseAddress!)
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                    outPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                        vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(halfN))
                    }
                }
            }
        }

        let maxPosLag = min(effLenB - 1, fftN / 2 - 1)
        let maxNegLag = min(effLenA - 1, fftN / 2 - 1)

        var bestLag = 0
        var bestVal = corr[0]

        for lag in 1...maxPosLag {
            let v = corr[lag]
            if v > bestVal {
                bestVal = v
                bestLag = lag
            }
        }
        for neg in 1...maxNegLag {
            let v = corr[fftN - neg]
            if v > bestVal {
                bestVal = v
                bestLag = -neg
            }
        }

        return bestLag
    }
}
