import Accelerate
import CryptoKit
import Foundation
import SonoKeepCore

/// Result of a canonical binary PCM verification between two audio files or decoded PCM streams.
public struct BinaryPCMCompareResult: Sendable, Hashable {
    public let isBitExact: Bool
    public let isWithinTolerance: Bool
    public let wasTruncated: Bool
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
        formatMismatchReason: String?,
        wasTruncated: Bool = false,
        isWithinTolerance: Bool = false
    ) {
        self.isBitExact = isBitExact
        self.isWithinTolerance = isWithinTolerance
        self.wasTruncated = wasTruncated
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

/// Cross-platform (macOS + iOS) bit-exact PCM comparator with streaming full-file SHA-256 fingerprinting,
/// bounded-memory (`< 10 MiB`) chunked comparison through EOF, and optional FFT cross-correlation sample-lag alignment.
public enum BinaryPCMComparator {
    /// 24-bit Float32 near-exact tolerance (`~ -120 dBFS`, safely above 24-bit LSB `1.19e-7`).
    /// Used exclusively for `isWithinTolerance`; `isBitExact` always requires strict `a == b` Float32 equality.
    public static let sampleTolerance: Double = 1e-6

    private static let streamChunkFrames: Int = 8_192
    private static let maxAlignmentDurationSeconds: Double = 20.0
    /// Caps mono-summed Float32 alignment scratch at ~3.66 MiB per stream (`960_000 * 4` bytes = 20 s at 48 kHz),
    /// keeping total peak RAM well under 10 MiB even for two 60-minute 192 kHz files.
    private static let maxAlignmentScratchFrames: Int = 960_000
    /// Compact left-channel fallback window (`256 KiB`) for anti-phase stereo signals where `L + R == 0`.
    private static let maxAntiPhaseFallbackFrames: Int = 65_536
    private static let maxFFTCorrelationSize: Int = 131_072
    private static let floorDeltaDB: Double = -200.0

    /// Decodes `urlA` and `urlB` via `AudioDecoderFactory` (works on both macOS and iOS),
    /// streams full-file canonical Float32 stereo SHA-256 hashes all the way to EOF,
    /// optionally recovers integer sample offset via bounded cross-correlation,
    /// and streams exact sample-by-sample comparison in bounded 8,192-frame chunks.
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

        return evaluateInMemoryStreams(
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

    // MARK: - Pass 1: Bounded-Memory Full-File Streaming Hash & Alignment Capture

    private struct StreamScanSummary {
        let totalFrames: Int
        let sampleRate: Double
        let channels: Int
        let sha256Hex: String
        let firstActiveFrame: Int?
        var alignMono: [Float]
        var alignFallbackLeft: [Float]
    }

    private static func compareSync(
        urlA: URL,
        urlB: URL,
        alignOffset: Bool,
        maxFramesToCompare: Int
    ) throws -> BinaryPCMCompareResult {
        try Task.checkCancellation()
        var scanA = try scanStreamPass1(
            url: urlA,
            maxFramesToCompare: maxFramesToCompare,
            captureAlignment: alignOffset
        )
        try Task.checkCancellation()
        var scanB = try scanStreamPass1(
            url: urlB,
            maxFramesToCompare: maxFramesToCompare,
            captureAlignment: alignOffset
        )
        try Task.checkCancellation()

        // 1. Validate format compatibility
        if abs(scanA.sampleRate - scanB.sampleRate) >= 1.0 {
            let reason = String(format: "Sample rate mismatch (%.0f Hz vs %.0f Hz)", scanA.sampleRate, scanB.sampleRate)
            return BinaryPCMCompareResult(
                isBitExact: false,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: scanA.sha256Hex,
                pcmSHA256B: scanB.sha256Hex,
                sampleRateA: scanA.sampleRate,
                sampleRateB: scanB.sampleRate,
                channelsA: scanA.channels,
                channelsB: scanB.channels,
                formatMismatchReason: reason,
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        if scanA.channels != scanB.channels {
            let reason = "Channel count mismatch (\(scanA.channels)ch vs \(scanB.channels)ch)"
            return BinaryPCMCompareResult(
                isBitExact: false,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: scanA.sha256Hex,
                pcmSHA256B: scanB.sha256Hex,
                sampleRateA: scanA.sampleRate,
                sampleRateB: scanB.sampleRate,
                channelsA: scanA.channels,
                channelsB: scanB.channels,
                formatMismatchReason: reason,
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        // 2. Reject empty audio streams (even when both streams have 0 frames)
        guard scanA.totalFrames > 0, scanB.totalFrames > 0 else {
            return BinaryPCMCompareResult(
                isBitExact: false,
                comparedFrames: 0,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: scanA.sha256Hex,
                pcmSHA256B: scanB.sha256Hex,
                sampleRateA: scanA.sampleRate,
                sampleRateB: scanB.sampleRate,
                channelsA: scanA.channels,
                channelsB: scanB.channels,
                formatMismatchReason: "Empty audio stream",
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        // 3. Fast-path exact full-file hash match (only when full file fits within comparison cap)
        if scanA.totalFrames == scanB.totalFrames
            && scanA.sha256Hex == scanB.sha256Hex
            && scanA.totalFrames <= maxFramesToCompare {
            return BinaryPCMCompareResult(
                isBitExact: true,
                comparedFrames: scanA.totalFrames,
                differingSamples: 0,
                maxSampleDelta: 0.0,
                maxDeltaDB: floorDeltaDB,
                offsetFrames: 0,
                pcmSHA256A: scanA.sha256Hex,
                pcmSHA256B: scanB.sha256Hex,
                sampleRateA: scanA.sampleRate,
                sampleRateB: scanB.sampleRate,
                channelsA: scanA.channels,
                channelsB: scanB.channels,
                formatMismatchReason: nil,
                wasTruncated: false,
                isWithinTolerance: true
            )
        }

        // 4. Determine integer sample offset from bounded <= 20 s alignment scratch (then immediately release buffers!)
        let chosenOffset: Int
        if alignOffset {
            chosenOffset = try estimateBestIntegerOffsetForFiles(
                urlA: urlA,
                urlB: urlB,
                scanA: scanA,
                scanB: scanB
            )
        } else {
            chosenOffset = 0
        }
        scanA.alignMono.removeAll(keepingCapacity: false)
        scanA.alignFallbackLeft.removeAll(keepingCapacity: false)
        scanB.alignMono.removeAll(keepingCapacity: false)
        scanB.alignFallbackLeft.removeAll(keepingCapacity: false)

        // 5. Pass 2: Stream exact stereo comparison in bounded 8,192-frame chunks through EOF (up to maxFramesToCompare)
        let isMono = (scanA.channels == 1 && scanB.channels == 1)
        let stats = try streamCompareAtOffset(
            urlA: urlA,
            urlB: urlB,
            totalFramesA: scanA.totalFrames,
            totalFramesB: scanB.totalFrames,
            channelsA: scanA.channels,
            channelsB: scanB.channels,
            offset: chosenOffset,
            isMono: isMono,
            maxFramesToCompare: maxFramesToCompare
        )

        let maxDeltaDB: Double = stats.maxDelta > 1e-10
            ? max(floorDeltaDB, 20.0 * log10(stats.maxDelta))
            : floorDeltaDB

        // Strict truth: isBitExact requires zero truncation, non-empty comparison, identical lengths,
        // zero sample lag, and exact Float32 bit equality across every sample.
        let isBitExact = !stats.wasTruncated
            && stats.comparedFrames > 0
            && scanA.totalFrames == scanB.totalFrames
            && chosenOffset == 0
            && stats.exactBitDifferingSamples == 0

        let lengthsAcceptableForTolerance = alignOffset
            ? (chosenOffset != 0 || scanA.totalFrames == scanB.totalFrames)
            : (scanA.totalFrames == scanB.totalFrames)
        let isWithinTolerance = !stats.wasTruncated
            && stats.comparedFrames > 0
            && stats.toleranceDifferingSamples == 0
            && lengthsAcceptableForTolerance

        return BinaryPCMCompareResult(
            isBitExact: isBitExact,
            comparedFrames: stats.comparedFrames,
            differingSamples: stats.exactBitDifferingSamples,
            maxSampleDelta: stats.maxDelta,
            maxDeltaDB: maxDeltaDB,
            offsetFrames: chosenOffset,
            pcmSHA256A: scanA.sha256Hex,
            pcmSHA256B: scanB.sha256Hex,
            sampleRateA: scanA.sampleRate,
            sampleRateB: scanB.sampleRate,
            channelsA: scanA.channels,
            channelsB: scanB.channels,
            formatMismatchReason: nil,
            wasTruncated: stats.wasTruncated,
            isWithinTolerance: isWithinTolerance
        )
    }

    /// Streams canonical stereo Float32 PCM all the way to EOF (never stopping early) to compute the exact
    /// full-file SHA-256 and capture a strictly bounded alignment scratch buffer (`<= 20 s` / `<= 3.66 MiB`).
    private static func scanStreamPass1(
        url: URL,
        maxFramesToCompare: Int,
        captureAlignment: Bool
    ) throws -> StreamScanSummary {
        let decoder = try AudioDecoderFactory.open(
            url: url,
            preferDoP: false,
            decimationFactor: .factor16
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let sampleRate = fmt.sampleRate > 0 ? fmt.sampleRate : 44_100.0
        let channels = max(1, fmt.channels)

        let durationFrames = Int(min(Double(maxAlignmentScratchFrames), max(1.0, sampleRate) * maxAlignmentDurationSeconds))
        let alignCap = captureAlignment ? min(maxFramesToCompare, durationFrames) : 0
        let fallbackCap = captureAlignment ? min(alignCap, maxAntiPhaseFallbackFrames) : 0

        let reserveHint: Int
        if alignCap > 0 {
            if fmt.totalFrames > 0 {
                reserveHint = min(alignCap, Int(min(fmt.totalFrames, Int64(alignCap))))
            } else {
                reserveHint = min(alignCap, 65_536)
            }
        } else {
            reserveHint = 0
        }

        var alignMono: [Float] = []
        alignMono.reserveCapacity(reserveHint)
        var alignFallbackLeft: [Float] = []
        if fallbackCap > 0 {
            alignFallbackLeft.reserveCapacity(min(reserveHint, fallbackCap))
        }

        var interleaved = [Float](repeating: 0.0, count: streamChunkFrames * channels)
        var chunkL = [Float](repeating: 0.0, count: streamChunkFrames)
        var chunkR = [Float](repeating: 0.0, count: streamChunkFrames)
        var canonicalHashWords = [UInt32](repeating: 0, count: streamChunkFrames * 2)
        var hasher = SHA256()

        var totalFrames = 0
        var firstActiveFrame: Int? = nil
        let onsetThreshold: Float = 1e-5

        while true {
            try Task.checkCancellation()
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: streamChunkFrames)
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
                canonicalHashWords[i * 2] = l.bitPattern.littleEndian
                canonicalHashWords[i * 2 + 1] = r.bitPattern.littleEndian

                if firstActiveFrame == nil && (abs(l) > onsetThreshold || abs(r) > onsetThreshold) {
                    firstActiveFrame = totalFrames + i
                }

                if alignMono.count < alignCap {
                    let mono = (channels == 1) ? l : (0.5 * (l + r))
                    alignMono.append(mono)
                }
                if alignFallbackLeft.count < fallbackCap {
                    alignFallbackLeft.append(l)
                }
            }

            canonicalHashWords.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: read * 2 * MemoryLayout<UInt32>.size))
            }

            totalFrames += read
        }

        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return StreamScanSummary(
            totalFrames: totalFrames,
            sampleRate: sampleRate,
            channels: channels,
            sha256Hex: hex,
            firstActiveFrame: firstActiveFrame,
            alignMono: alignMono,
            alignFallbackLeft: alignFallbackLeft
        )
    }

    // MARK: - Pass 2: Bounded 8,192-Frame Chunked Streaming Comparison

    private struct StreamComparisonStats {
        let comparedFrames: Int
        let exactBitDifferingSamples: Int
        let toleranceDifferingSamples: Int
        let maxDelta: Double
        let mse: Double
        let wasTruncated: Bool
    }

    private static func streamCompareAtOffset(
        urlA: URL,
        urlB: URL,
        totalFramesA: Int,
        totalFramesB: Int,
        channelsA: Int,
        channelsB: Int,
        offset: Int,
        isMono: Bool,
        maxFramesToCompare: Int
    ) throws -> StreamComparisonStats {
        let startA = max(0, -offset)
        let startB = max(0, offset)
        let availableOverlap = max(0, min(totalFramesA - startA, totalFramesB - startB))
        guard availableOverlap > 0 else {
            return StreamComparisonStats(
                comparedFrames: 0,
                exactBitDifferingSamples: 0,
                toleranceDifferingSamples: 0,
                maxDelta: 0.0,
                mse: Double.infinity,
                wasTruncated: false
            )
        }

        let targetCompare = min(availableOverlap, maxFramesToCompare)
        let wasTruncated = availableOverlap > maxFramesToCompare

        let decA = try AudioDecoderFactory.open(url: urlA, preferDoP: false, decimationFactor: .factor16)
        defer { decA.close() }
        let decB = try AudioDecoderFactory.open(url: urlB, preferDoP: false, decimationFactor: .factor16)
        defer { decB.close() }

        if startA > 0 {
            try advanceDecoder(decA, byFrames: startA, channels: channelsA)
        }
        if startB > 0 {
            try advanceDecoder(decB, byFrames: startB, channels: channelsB)
        }

        var interleavedA = [Float](repeating: 0.0, count: streamChunkFrames * channelsA)
        var interleavedB = [Float](repeating: 0.0, count: streamChunkFrames * channelsB)
        var bufLA = [Float](repeating: 0.0, count: streamChunkFrames)
        var bufRA = [Float](repeating: 0.0, count: streamChunkFrames)
        var bufLB = [Float](repeating: 0.0, count: streamChunkFrames)
        var bufRB = [Float](repeating: 0.0, count: streamChunkFrames)

        var comparedFrames = 0
        var exactDiff = 0
        var tolDiff = 0
        var maxDelta = 0.0
        var sumSq = 0.0

        while comparedFrames < targetCompare {
            try Task.checkCancellation()
            let request = min(streamChunkFrames, targetCompare - comparedFrames)
            let readA = try readStereoChunk(
                from: decA,
                channels: channelsA,
                interleaved: &interleavedA,
                left: &bufLA,
                right: &bufRA,
                targetFrames: request
            )
            let readB = try readStereoChunk(
                from: decB,
                channels: channelsB,
                interleaved: &interleavedB,
                left: &bufLB,
                right: &bufRB,
                targetFrames: request
            )
            let count = min(readA, readB)
            guard count > 0 else { break }

            if isMono {
                for i in 0..<count {
                    let a = canonicalFloat(bufLA[i])
                    let b = canonicalFloat(bufLB[i])
                    if a != b {
                        exactDiff += 1
                        let d = abs(Double(a) - Double(b))
                        if d > sampleTolerance { tolDiff += 1 }
                        if d > maxDelta { maxDelta = d }
                        sumSq += d * d
                    }
                }
            } else {
                for i in 0..<count {
                    let aL = canonicalFloat(bufLA[i])
                    let bL = canonicalFloat(bufLB[i])
                    if aL != bL {
                        exactDiff += 1
                        let dL = abs(Double(aL) - Double(bL))
                        if dL > sampleTolerance { tolDiff += 1 }
                        if dL > maxDelta { maxDelta = dL }
                        sumSq += dL * dL
                    }
                    let aR = canonicalFloat(bufRA[i])
                    let bR = canonicalFloat(bufRB[i])
                    if aR != bR {
                        exactDiff += 1
                        let dR = abs(Double(aR) - Double(bR))
                        if dR > sampleTolerance { tolDiff += 1 }
                        if dR > maxDelta { maxDelta = dR }
                        sumSq += dR * dR
                    }
                }
            }

            comparedFrames += count
            if count < request { break }
        }

        let sampleDivisor = Double(max(1, comparedFrames * (isMono ? 1 : 2)))
        return StreamComparisonStats(
            comparedFrames: comparedFrames,
            exactBitDifferingSamples: exactDiff,
            toleranceDifferingSamples: tolDiff,
            maxDelta: maxDelta,
            mse: sumSq / sampleDivisor,
            wasTruncated: wasTruncated
        )
    }

    private static func advanceDecoder(
        _ decoder: any PCMStreamDecoder,
        byFrames framesToSkip: Int,
        channels: Int
    ) throws {
        guard framesToSkip > 0 else { return }
        // For moderate skips, drain decoded frames directly for guaranteed sample-exact positioning on every codec.
        if framesToSkip <= 65_536 {
            var scratch = [Float](repeating: 0.0, count: streamChunkFrames * channels)
            var skipped = 0
            while skipped < framesToSkip {
                let req = min(streamChunkFrames, framesToSkip - skipped)
                let read = try scratch.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: req)
                }
                if read <= 0 { break }
                skipped += read
            }
            return
        }
        try decoder.seek(toFrame: Int64(framesToSkip))
    }

    private static func readStereoChunk(
        from decoder: any PCMStreamDecoder,
        channels: Int,
        interleaved: inout [Float],
        left: inout [Float],
        right: inout [Float],
        targetFrames: Int
    ) throws -> Int {
        var filled = 0
        while filled < targetFrames {
            let need = targetFrames - filled
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: need)
            }
            guard read > 0 else { break }
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    StreamingStereoResampler.deinterleaveToStereo(
                        interleaved: interleaved,
                        channels: channels,
                        frames: read,
                        isDoP: false,
                        left: lBuf.baseAddress!.advanced(by: filled),
                        right: rBuf.baseAddress!.advanced(by: filled)
                    )
                }
            }
            filled += read
        }
        return filled
    }

    // MARK: - Canonical Float & Hashing Helpers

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
        let blockSize = streamChunkFrames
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

    // MARK: - In-Memory Evaluation (Unit Test Helper)

    private static func evaluateInMemoryStreams(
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
                formatMismatchReason: reason,
                wasTruncated: false,
                isWithinTolerance: false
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
                formatMismatchReason: reason,
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        guard frameCountA > 0, frameCountB > 0 else {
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
                formatMismatchReason: "Empty audio stream",
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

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
                formatMismatchReason: nil,
                wasTruncated: false,
                isWithinTolerance: true
            )
        }

        let isMono = (channelsA == 1 && channelsB == 1)
        let chosenOffset: Int
        if alignOffset {
            chosenOffset = estimateBestIntegerOffsetStereo(
                leftA: leftA,
                rightA: rightA,
                frameCountA: frameCountA,
                leftB: leftB,
                rightB: rightB,
                frameCountB: frameCountB,
                isMono: isMono
            )
        } else {
            chosenOffset = 0
        }

        let stats = compareInMemoryAtOffset(
            leftA: leftA,
            rightA: rightA,
            frameCountA: frameCountA,
            leftB: leftB,
            rightB: rightB,
            frameCountB: frameCountB,
            offset: chosenOffset,
            isMono: isMono
        )

        let maxDeltaDB: Double = stats.maxDelta > 1e-10
            ? max(floorDeltaDB, 20.0 * log10(stats.maxDelta))
            : floorDeltaDB

        let isBitExact = stats.comparedFrames > 0
            && frameCountA == frameCountB
            && chosenOffset == 0
            && stats.exactBitDifferingSamples == 0

        let lengthsAcceptableForTolerance = alignOffset
            ? (chosenOffset != 0 || frameCountA == frameCountB)
            : (frameCountA == frameCountB)
        let isWithinTolerance = stats.comparedFrames > 0
            && stats.toleranceDifferingSamples == 0
            && lengthsAcceptableForTolerance

        return BinaryPCMCompareResult(
            isBitExact: isBitExact,
            comparedFrames: stats.comparedFrames,
            differingSamples: stats.exactBitDifferingSamples,
            maxSampleDelta: stats.maxDelta,
            maxDeltaDB: maxDeltaDB,
            offsetFrames: chosenOffset,
            pcmSHA256A: hashA,
            pcmSHA256B: hashB,
            sampleRateA: sampleRateA,
            sampleRateB: sampleRateB,
            channelsA: channelsA,
            channelsB: channelsB,
            formatMismatchReason: nil,
            wasTruncated: false,
            isWithinTolerance: isWithinTolerance
        )
    }

    // MARK: - Sample Comparison & Bounded FFT Cross-Correlation Alignment

    private struct OffsetComparisonStats {
        let comparedFrames: Int
        let exactBitDifferingSamples: Int
        let toleranceDifferingSamples: Int
        let maxDelta: Double
        let mse: Double
    }

    private static func compareInMemoryAtOffset(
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
            return OffsetComparisonStats(
                comparedFrames: 0,
                exactBitDifferingSamples: 0,
                toleranceDifferingSamples: 0,
                maxDelta: 0.0,
                mse: Double.infinity
            )
        }
        let count = maxFramesCap.map { min(available, $0) } ?? available

        var exactDiff = 0
        var tolDiff = 0
        var maxDelta = 0.0
        var sumSq = 0.0

        if isMono {
            for i in 0..<count {
                let a = canonicalFloat(leftA[startA + i])
                let b = canonicalFloat(leftB[startB + i])
                if a != b {
                    exactDiff += 1
                    let d = abs(Double(a) - Double(b))
                    if d > sampleTolerance { tolDiff += 1 }
                    if d > maxDelta { maxDelta = d }
                    sumSq += d * d
                }
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                exactBitDifferingSamples: exactDiff,
                toleranceDifferingSamples: tolDiff,
                maxDelta: maxDelta,
                mse: sumSq / Double(count)
            )
        } else {
            for i in 0..<count {
                let aL = canonicalFloat(leftA[startA + i])
                let bL = canonicalFloat(leftB[startB + i])
                if aL != bL {
                    exactDiff += 1
                    let dL = abs(Double(aL) - Double(bL))
                    if dL > sampleTolerance { tolDiff += 1 }
                    if dL > maxDelta { maxDelta = dL }
                    sumSq += dL * dL
                }
                let aR = canonicalFloat(rightA[startA + i])
                let bR = canonicalFloat(rightB[startB + i])
                if aR != bR {
                    exactDiff += 1
                    let dR = abs(Double(aR) - Double(bR))
                    if dR > sampleTolerance { tolDiff += 1 }
                    if dR > maxDelta { maxDelta = dR }
                    sumSq += dR * dR
                }
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                exactBitDifferingSamples: exactDiff,
                toleranceDifferingSamples: tolDiff,
                maxDelta: maxDelta,
                mse: sumSq / Double(count * 2)
            )
        }
    }

    private static func compareMonoAtOffset(
        a: [Float],
        b: [Float],
        offset: Int,
        maxFramesCap: Int
    ) -> OffsetComparisonStats {
        let startA = max(0, -offset)
        let startB = max(0, offset)
        let available = min(a.count - startA, b.count - startB)
        guard available > 0 else {
            return OffsetComparisonStats(
                comparedFrames: 0,
                exactBitDifferingSamples: 0,
                toleranceDifferingSamples: 0,
                maxDelta: 0.0,
                mse: Double.infinity
            )
        }
        let count = min(available, maxFramesCap)
        var exactDiff = 0
        var tolDiff = 0
        var maxDelta = 0.0
        var sumSq = 0.0
        for i in 0..<count {
            let va = a[startA + i]
            let vb = b[startB + i]
            if va != vb {
                exactDiff += 1
                let d = abs(Double(va) - Double(vb))
                if d > sampleTolerance { tolDiff += 1 }
                if d > maxDelta { maxDelta = d }
                sumSq += d * d
            }
        }
        return OffsetComparisonStats(
            comparedFrames: count,
            exactBitDifferingSamples: exactDiff,
            toleranceDifferingSamples: tolDiff,
            maxDelta: maxDelta,
            mse: sumSq / Double(count)
        )
    }

    private static func signalEnergy(_ buf: [Float], limit: Int) -> Double {
        let n = min(buf.count, limit)
        var e = 0.0
        for i in 0..<n {
            let v = Double(buf[i])
            e += v * v
        }
        return e
    }

    private static func estimateBestIntegerOffsetForFiles(
        urlA: URL,
        urlB: URL,
        scanA: StreamScanSummary,
        scanB: StreamScanSummary
    ) throws -> Int {
        let useFallback = signalEnergy(scanA.alignMono, limit: scanA.alignMono.count) <= 1e-12
            || signalEnergy(scanB.alignMono, limit: scanB.alignMono.count) <= 1e-12
        let sigA = useFallback ? scanA.alignFallbackLeft : scanA.alignMono
        let sigB = useFallback ? scanB.alignFallbackLeft : scanB.alignMono

        let evalCap = min(max(sigA.count, sigB.count), 131_072)
        let minRequiredTotalOverlap = max(1, min(scanA.totalFrames, scanB.totalFrames) / 4)
        let minRequiredScratchOverlap = max(1, min(sigA.count, sigB.count) / 4)

        var candidates: [Int] = [0]
        var seen: Set<Int> = [0]
        func addCandidate(_ lag: Int) {
            if !seen.contains(lag) {
                seen.insert(lag)
                candidates.append(lag)
            }
        }

        // 1. Onset-based coarse offset catches arbitrarily large leading-silence shifts
        var coarseOffset = 0
        if let oA = scanA.firstActiveFrame, let oB = scanB.firstActiveFrame {
            coarseOffset = oB - oA
            addCandidate(coarseOffset)
        }

        // 2. Zero-padded FFT cross-correlation over bounded alignment window
        let winA = min(sigA.count, maxFFTCorrelationSize / 2)
        let winB = min(sigB.count, maxFFTCorrelationSize / 2)
        if let fftLag = fftCrossCorrelationLagMono(a: sigA, startA: 0, lenA: winA, b: sigB, startB: 0, lenB: winB) {
            addCandidate(fftLag)
        }

        // 3. Onset-centered FFT refinement when onset falls inside the bounded window
        if let oA = scanA.firstActiveFrame,
           let oB = scanB.firstActiveFrame,
           abs(coarseOffset) > 1024,
           oA < sigA.count,
           oB < sigB.count {
            let maxWin = maxFFTCorrelationSize / 4
            let rWinA = min(sigA.count - oA, maxWin)
            let rWinB = min(sigB.count - oB, maxWin)
            if rWinA >= 64, rWinB >= 64,
               let delta = fftCrossCorrelationLagMono(a: sigA, startA: oA, lenA: rWinA, b: sigB, startB: oB, lenB: rWinB) {
                addCandidate(coarseOffset + delta)
            }
        }

        let stats0 = compareMonoAtOffset(a: sigA, b: sigB, offset: 0, maxFramesCap: evalCap)
        var bestOffset = 0
        var bestStats = stats0
        let isMono = (scanA.channels == 1 && scanB.channels == 1)

        for candidate in candidates where candidate != 0 {
            let startA = max(0, -candidate)
            let startB = max(0, candidate)
            let totalOverlap = min(scanA.totalFrames - startA, scanB.totalFrames - startB)
            guard totalOverlap >= minRequiredTotalOverlap else { continue }

            let scratchOverlap = min(sigA.count - startA, sigB.count - startB)
            let s: OffsetComparisonStats
            if scratchOverlap >= minRequiredScratchOverlap {
                s = compareMonoAtOffset(a: sigA, b: sigB, offset: candidate, maxFramesCap: evalCap)
            } else {
                // Candidate shift exceeds the 20s scratch window: verify via bounded 16,384-frame streaming peek.
                let peek = try streamCompareAtOffset(
                    urlA: urlA,
                    urlB: urlB,
                    totalFramesA: scanA.totalFrames,
                    totalFramesB: scanB.totalFrames,
                    channelsA: scanA.channels,
                    channelsB: scanB.channels,
                    offset: candidate,
                    isMono: isMono,
                    maxFramesToCompare: 16_384
                )
                s = OffsetComparisonStats(
                    comparedFrames: peek.comparedFrames,
                    exactBitDifferingSamples: peek.exactBitDifferingSamples,
                    toleranceDifferingSamples: peek.toleranceDifferingSamples,
                    maxDelta: peek.maxDelta,
                    mse: peek.mse
                )
            }

            let strictlyBetterTol = s.toleranceDifferingSamples < bestStats.toleranceDifferingSamples && s.mse < bestStats.mse * 0.5
            let strictlyBetterMSE = s.toleranceDifferingSamples == bestStats.toleranceDifferingSamples && s.mse < bestStats.mse * 0.5
            if strictlyBetterTol || strictlyBetterMSE {
                bestOffset = candidate
                bestStats = s
            }
        }

        return bestOffset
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

    private static func estimateBestIntegerOffsetStereo(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        isMono: Bool
    ) -> Int {
        let minRequiredOverlap = max(1, min(frameCountA, frameCountB) / 4)
        let evalCap = min(max(frameCountA, frameCountB), 131_072)
        let stats0 = compareInMemoryAtOffset(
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

        let onsetA = firstActiveFrame(left: leftA, right: rightA, frameCount: frameCountA)
        let onsetB = firstActiveFrame(left: leftB, right: rightB, frameCount: frameCountB)
        var coarseOffset = 0
        if let oA = onsetA, let oB = onsetB {
            coarseOffset = oB - oA
            addCandidate(coarseOffset)
        }

        // Build bounded mono-summed scratch (<= maxAlignmentScratchFrames) for FFT cross-correlation
        let capA = min(frameCountA, maxAlignmentScratchFrames)
        let capB = min(frameCountB, maxAlignmentScratchFrames)
        var monoA = [Float](repeating: 0.0, count: capA)
        var monoB = [Float](repeating: 0.0, count: capB)
        var energyA = 0.0
        var energyB = 0.0
        for i in 0..<capA {
            let v = isMono ? leftA[i] : 0.5 * (leftA[i] + rightA[i])
            monoA[i] = v
            energyA += Double(v) * Double(v)
        }
        for i in 0..<capB {
            let v = isMono ? leftB[i] : 0.5 * (leftB[i] + rightB[i])
            monoB[i] = v
            energyB += Double(v) * Double(v)
        }
        if !isMono && (energyA <= 1e-12 || energyB <= 1e-12) {
            for i in 0..<capA { monoA[i] = leftA[i] }
            for i in 0..<capB { monoB[i] = leftB[i] }
        }

        let winA = min(capA, maxFFTCorrelationSize / 2)
        let winB = min(capB, maxFFTCorrelationSize / 2)
        if let fftLag = fftCrossCorrelationLagMono(a: monoA, startA: 0, lenA: winA, b: monoB, startB: 0, lenB: winB) {
            addCandidate(fftLag)
        }

        if let oA = onsetA, let oB = onsetB, abs(coarseOffset) > 1024, oA < capA, oB < capB {
            let maxWin = maxFFTCorrelationSize / 4
            let rWinA = min(capA - oA, maxWin)
            let rWinB = min(capB - oB, maxWin)
            if rWinA >= 64, rWinB >= 64,
               let refinedDelta = fftCrossCorrelationLagMono(a: monoA, startA: oA, lenA: rWinA, b: monoB, startB: oB, lenB: rWinB) {
                addCandidate(coarseOffset + refinedDelta)
            }
        }

        var bestOffset = 0
        var bestStats = stats0
        for candidate in candidates where candidate != 0 {
            let startA = max(0, -candidate)
            let startB = max(0, candidate)
            let overlap = min(frameCountA - startA, frameCountB - startB)
            guard overlap >= minRequiredOverlap else { continue }

            let s = compareInMemoryAtOffset(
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
            let strictlyBetterTol = s.toleranceDifferingSamples < bestStats.toleranceDifferingSamples && s.mse < bestStats.mse * 0.5
            let strictlyBetterMSE = s.toleranceDifferingSamples == bestStats.toleranceDifferingSamples && s.mse < bestStats.mse * 0.5
            if strictlyBetterTol || strictlyBetterMSE {
                bestOffset = candidate
                bestStats = s
            }
        }

        return bestOffset
    }

    /// Computes linear cross-correlation `R[k] = sum_n x[n] * y[n + k]` using zero-padded `vDSP_fft_zrip`
    /// and returns the integer lag `k` maximizing `R[k]` (zero circular aliasing).
    private static func fftCrossCorrelationLagMono(
        a: [Float],
        startA: Int,
        lenA: Int,
        b: [Float],
        startB: Int,
        lenB: Int
    ) -> Int? {
        guard lenA >= 16, lenB >= 16 else { return nil }
        let linearLen = lenA + lenB - 1
        var fftN = 64
        while fftN < linearLen && fftN < maxFFTCorrelationSize {
            fftN <<= 1
        }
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
        for i in 0..<effLenA {
            let v = a[startA + i]
            xBuf[i] = v
            energyA += Double(v) * Double(v)
        }
        for i in 0..<effLenB {
            let v = b[startB + i]
            yBuf[i] = v
            energyB += Double(v) * Double(v)
        }
        guard energyA > 1e-12, energyB > 1e-12 else { return nil }

        var xReal = [Float](repeating: 0.0, count: halfN)
        var xImag = [Float](repeating: 0.0, count: halfN)
        var yReal = [Float](repeating: 0.0, count: halfN)
        var yImag = [Float](repeating: 0.0, count: halfN)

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

        // In-place R = conj(X) * Y stored back into (xReal, xImag), then IFFT back into xBuf (reuses memory!).
        xReal[0] = xReal[0] * yReal[0]
        xImag[0] = xImag[0] * yImag[0]
        for k in 1..<halfN {
            let xr = xReal[k]
            let xi = xImag[k]
            let yr = yReal[k]
            let yi = yImag[k]
            xReal[k] = xr * yr + xi * yi
            xImag[k] = xr * yi - xi * yr
        }

        xReal.withUnsafeMutableBufferPointer { rr in
            xImag.withUnsafeMutableBufferPointer { ri in
                xBuf.withUnsafeMutableBufferPointer { outPtr in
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
        var bestVal = xBuf[0]

        if maxPosLag >= 1 {
            for lag in 1...maxPosLag {
                let v = xBuf[lag]
                if v > bestVal {
                    bestVal = v
                    bestLag = lag
                }
            }
        }
        if maxNegLag >= 1 {
            for neg in 1...maxNegLag {
                let v = xBuf[fftN - neg]
                if v > bestVal {
                    bestVal = v
                    bestLag = -neg
                }
            }
        }

        return bestLag
    }
}
