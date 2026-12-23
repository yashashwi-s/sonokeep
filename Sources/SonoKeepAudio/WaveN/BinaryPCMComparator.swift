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

    /// Computes a single-pass, bounded-memory SHA-256 hex fingerprint over raw multi-channel Float32 PCM
    /// streamed all the way to EOF (normalizing only `-0.0` to `+0.0`).
    /// Rejects invalid formats, empty streams, and non-finite (`NaN`/`±Inf`) samples.
    public static func computePCMSHA256(url: URL) throws -> String {
        try Task.checkCancellation()
        let decoder = try AudioDecoderFactory.open(
            url: url,
            preferDoP: false,
            decimationFactor: .factor16
        )
        defer { decoder.close() }

        let fmt = decoder.format
        guard fmt.sampleRate.isFinite, fmt.sampleRate > 0.0 else {
            throw SonoKeepError.corruptFile(String(localized: "Invalid audio sample rate (\(String(fmt.sampleRate)) Hz)"))
        }
        guard fmt.channels >= 1 else {
            throw SonoKeepError.corruptFile(String(localized: "Invalid audio channel count (\(String(fmt.channels)))"))
        }

        let channels = fmt.channels
        var interleaved = [Float](repeating: 0.0, count: streamChunkFrames * channels)
        var hashWords = [UInt32](repeating: 0, count: streamChunkFrames * channels)
        var hasher = SHA256()
        var totalFrames = 0

        while true {
            try Task.checkCancellation()
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: streamChunkFrames)
            }
            guard read > 0 else { break }

            let sampleCount = read * channels
            for idx in 0..<sampleCount {
                let raw = interleaved[idx]
                guard raw.isFinite else {
                    throw SonoKeepError.corruptFile(String(localized: "Audio stream contains non-finite PCM sample at frame \(String(totalFrames + idx / channels))"))
                }
                let s: Float = (raw == 0.0) ? 0.0 : raw
                hashWords[idx] = s.bitPattern.littleEndian
            }
            hashWords.withUnsafeBytes { rawBuf in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: rawBuf.baseAddress, count: sampleCount * MemoryLayout<UInt32>.size))
            }
            totalFrames += read
        }

        guard totalFrames > 0 else {
            throw SonoKeepError.corruptFile(String(localized: "Empty audio stream"))
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Direct in-memory comparison over mono or stereo Float32 streams (reusable in unit tests without disk I/O).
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
        let isMonoA = (channelsA == 1)
        let isMonoB = (channelsB == 1)
        let countA = isMonoA ? leftA.count : min(leftA.count, rightA.count)
        let countB = isMonoB ? leftB.count : min(leftB.count, rightB.count)
        let (hashA, nonFiniteA) = canonicalInMemorySHA256(left: leftA, right: rightA, frameCount: countA, isMono: isMonoA)
        let (hashB, nonFiniteB) = canonicalInMemorySHA256(left: leftB, right: rightB, frameCount: countB, isMono: isMonoB)

        return evaluateInMemoryStreams(
            leftA: leftA,
            rightA: rightA,
            frameCountA: countA,
            sampleRateA: sampleRateA,
            channelsA: channelsA,
            hashA: hashA,
            hasNonFiniteA: nonFiniteA,
            leftB: leftB,
            rightB: rightB,
            frameCountB: countB,
            sampleRateB: sampleRateB,
            channelsB: channelsB,
            hashB: hashB,
            hasNonFiniteB: nonFiniteB,
            alignOffset: alignOffset
        )
    }

    // MARK: - Pass 1: Bounded-Memory Full-File Streaming Hash & Alignment Capture

    private struct StreamScanSummary {
        let totalFrames: Int
        let sampleRate: Double
        let channels: Int
        let sha256Hex: String
        let hasNonFiniteSamples: Bool
        let firstActiveFrame: Int?
        let lastActiveFrame: Int?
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
            let reason = String(localized: "Sample rate mismatch (\(String(format: "%.0f", scanA.sampleRate)) Hz vs \(String(format: "%.0f", scanB.sampleRate)) Hz)")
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
            let reason = String(localized: "Channel count mismatch (\(scanA.channels)ch vs \(scanB.channels)ch)")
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
                formatMismatchReason: String(localized: "Empty audio stream"),
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        // 3. Fast-path exact full-file hash match (only when finite and full file fits within comparison cap)
        if !scanA.hasNonFiniteSamples
            && !scanB.hasNonFiniteSamples
            && scanA.totalFrames == scanB.totalFrames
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

        // 5. Pass 2: Stream exact multi-channel comparison in bounded 8,192-frame chunks through EOF (up to maxFramesToCompare)
        let stats = try streamCompareAtOffset(
            urlA: urlA,
            urlB: urlB,
            totalFramesA: scanA.totalFrames,
            totalFramesB: scanB.totalFrames,
            channels: scanA.channels,
            offset: chosenOffset,
            extraSkip: 0,
            maxFramesToCompare: maxFramesToCompare
        )

        let anyNonFinite = scanA.hasNonFiniteSamples || scanB.hasNonFiniteSamples || !stats.maxDelta.isFinite
        let maxDeltaDB: Double
        if !stats.maxDelta.isFinite {
            maxDeltaDB = Double.infinity
        } else if stats.maxDelta > 1e-10 {
            maxDeltaDB = max(floorDeltaDB, 20.0 * log10(stats.maxDelta))
        } else {
            maxDeltaDB = floorDeltaDB
        }

        // Strict truth: isBitExact requires zero truncation, finite samples, non-empty comparison, identical lengths,
        // zero sample lag, and exact Float32 bit equality across every sample of every channel.
        let isBitExact = !anyNonFinite
            && !stats.wasTruncated
            && stats.comparedFrames > 0
            && scanA.totalFrames == scanB.totalFrames
            && chosenOffset == 0
            && stats.exactBitDifferingSamples == 0

        let lengthsAcceptableForTolerance = areLengthsAcceptableForTolerance(
            alignOffset: alignOffset,
            chosenOffset: chosenOffset,
            totalFramesA: scanA.totalFrames,
            totalFramesB: scanB.totalFrames,
            comparedFrames: stats.comparedFrames,
            sampleRate: scanA.sampleRate,
            firstActiveA: scanA.firstActiveFrame,
            lastActiveA: scanA.lastActiveFrame,
            firstActiveB: scanB.firstActiveFrame,
            lastActiveB: scanB.lastActiveFrame
        )
        let isWithinTolerance = !anyNonFinite
            && !stats.wasTruncated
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

    /// Streams canonical multi-channel Float32 PCM all the way to EOF (never stopping early) to compute the exact
    /// full-file SHA-256 across ALL channels and capture a strictly bounded alignment scratch buffer (`<= 20 s` / `<= 3.66 MiB`).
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
        guard fmt.sampleRate.isFinite, fmt.sampleRate > 0.0 else {
            throw SonoKeepError.corruptFile(String(localized: "Invalid audio sample rate (\(String(fmt.sampleRate)) Hz)"))
        }
        guard fmt.channels >= 1 else {
            throw SonoKeepError.corruptFile(String(localized: "Invalid audio channel count (\(String(fmt.channels)))"))
        }
        let sampleRate = fmt.sampleRate
        let channels = fmt.channels

        let durationFrames = Int(min(Double(maxAlignmentScratchFrames), sampleRate * maxAlignmentDurationSeconds))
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
        var canonicalHashWords = [UInt32](repeating: 0, count: streamChunkFrames * channels)
        var hasher = SHA256()

        var totalFrames = 0
        var hasNonFiniteSamples = false
        var firstActiveFrame: Int? = nil
        var lastActiveFrame: Int? = nil
        let onsetThreshold: Float = 1e-5
        let invChannels = 1.0 / Float(channels)

        while true {
            try Task.checkCancellation()
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!, maxFrames: streamChunkFrames)
            }
            guard read > 0 else { break }

            for i in 0..<read {
                let base = i * channels
                var monoSum: Float = 0.0
                var frameActive = false
                for c in 0..<channels {
                    let rawSample = interleaved[base + c]
                    if !rawSample.isFinite {
                        hasNonFiniteSamples = true
                    }
                    let s = canonicalFloat(rawSample)
                    canonicalHashWords[base + c] = s.bitPattern.littleEndian
                    if s.isFinite {
                        if abs(s) > onsetThreshold {
                            frameActive = true
                        }
                        monoSum += s
                    }
                }

                if frameActive {
                    let absFrame = totalFrames + i
                    if firstActiveFrame == nil {
                        firstActiveFrame = absFrame
                    }
                    lastActiveFrame = absFrame
                }

                if alignMono.count < alignCap {
                    alignMono.append(monoSum * invChannels)
                }
                if alignFallbackLeft.count < fallbackCap {
                    let ch0 = interleaved[base]
                    alignFallbackLeft.append(ch0.isFinite ? canonicalFloat(ch0) : 0.0)
                }
            }

            canonicalHashWords.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: read * channels * MemoryLayout<UInt32>.size))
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
            hasNonFiniteSamples: hasNonFiniteSamples,
            firstActiveFrame: firstActiveFrame,
            lastActiveFrame: lastActiveFrame,
            alignMono: alignMono,
            alignFallbackLeft: alignFallbackLeft
        )
    }

    // MARK: - Pass 2: Bounded 8,192-Frame Chunked Multi-Channel Streaming Comparison

    private struct StreamComparisonStats {
        let comparedFrames: Int
        let comparedSamples: Int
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
        channels: Int,
        offset: Int,
        extraSkip: Int = 0,
        maxFramesToCompare: Int
    ) throws -> StreamComparisonStats {
        let startA = max(0, -offset) + max(0, extraSkip)
        let startB = max(0, offset) + max(0, extraSkip)
        let availableOverlap = max(0, min(totalFramesA - startA, totalFramesB - startB))
        guard availableOverlap > 0 else {
            return StreamComparisonStats(
                comparedFrames: 0,
                comparedSamples: 0,
                exactBitDifferingSamples: 0,
                toleranceDifferingSamples: 0,
                maxDelta: 0.0,
                mse: Double.infinity,
                wasTruncated: false
            )
        }

        let targetCompare = min(availableOverlap, maxFramesToCompare)
        let capTruncated = availableOverlap > maxFramesToCompare

        let decA = try AudioDecoderFactory.open(url: urlA, preferDoP: false, decimationFactor: .factor16)
        defer { decA.close() }
        let decB = try AudioDecoderFactory.open(url: urlB, preferDoP: false, decimationFactor: .factor16)
        defer { decB.close() }

        if startA > 0 {
            try advanceDecoder(decA, byFrames: startA, channels: channels)
        }
        if startB > 0 {
            try advanceDecoder(decB, byFrames: startB, channels: channels)
        }

        var interleavedA = [Float](repeating: 0.0, count: streamChunkFrames * channels)
        var interleavedB = [Float](repeating: 0.0, count: streamChunkFrames * channels)

        var comparedFrames = 0
        var exactDiff = 0
        var tolDiff = 0
        var maxDelta = 0.0
        var sumSq = 0.0

        while comparedFrames < targetCompare {
            try Task.checkCancellation()
            let request = min(streamChunkFrames, targetCompare - comparedFrames)
            let readA = try readInterleavedChunk(
                from: decA,
                channels: channels,
                interleaved: &interleavedA,
                targetFrames: request
            )
            let readB = try readInterleavedChunk(
                from: decB,
                channels: channels,
                interleaved: &interleavedB,
                targetFrames: request
            )
            let count = min(readA, readB)
            guard count > 0 else { break }

            let sampleCount = count * channels
            for idx in 0..<sampleCount {
                let a = canonicalFloat(interleavedA[idx])
                let b = canonicalFloat(interleavedB[idx])
                if !a.isFinite || !b.isFinite {
                    exactDiff += 1
                    tolDiff += 1
                    maxDelta = Double.infinity
                    sumSq = Double.infinity
                } else if a != b {
                    exactDiff += 1
                    let d = abs(Double(a) - Double(b))
                    if d > sampleTolerance { tolDiff += 1 }
                    if d > maxDelta { maxDelta = d }
                    if sumSq.isFinite { sumSq += d * d }
                }
            }

            comparedFrames += count
            if count < request { break }
        }

        let comparedSamples = comparedFrames * channels
        let sampleDivisor = Double(max(1, comparedSamples))
        let wasTruncated = capTruncated || (comparedFrames < targetCompare)
        return StreamComparisonStats(
            comparedFrames: comparedFrames,
            comparedSamples: comparedSamples,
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

    private static func readInterleavedChunk(
        from decoder: any PCMStreamDecoder,
        channels: Int,
        interleaved: inout [Float],
        targetFrames: Int
    ) throws -> Int {
        var filled = 0
        while filled < targetFrames {
            let need = targetFrames - filled
            let read = try interleaved.withUnsafeMutableBufferPointer { buf -> Int in
                try decoder.readFrames(into: buf.baseAddress!.advanced(by: filled * channels), maxFrames: need)
            }
            guard read > 0 else { break }
            filled += read
        }
        return filled
    }

    // MARK: - Canonical Float, Tolerance & Hashing Helpers

    @inline(__always)
    private static func canonicalFloat(_ value: Float) -> Float {
        // Normalize ONLY -0.0 to +0.0. Preserve NaN / ±Inf so non-finite samples are hashed verbatim and rejected as mismatches.
        if value == 0.0 {
            return 0.0
        }
        return value
    }

    private static func areLengthsAcceptableForTolerance(
        alignOffset: Bool,
        chosenOffset: Int,
        totalFramesA: Int,
        totalFramesB: Int,
        comparedFrames: Int,
        sampleRate: Double,
        firstActiveA: Int?,
        lastActiveA: Int?,
        firstActiveB: Int?,
        lastActiveB: Int?
    ) -> Bool {
        guard comparedFrames > 0 else { return false }
        if !alignOffset || chosenOffset == 0 {
            return totalFramesA == totalFramesB
        }
        let startA = max(0, -chosenOffset)
        let startB = max(0, chosenOffset)
        let endA = startA + comparedFrames
        let endB = startB + comparedFrames

        // Every non-silent active frame in both A and B must fall inside the aligned overlap.
        if let fA = firstActiveA, fA < startA { return false }
        if let lA = lastActiveA, lA >= endA { return false }
        if let fB = firstActiveB, fB < startB { return false }
        if let lB = lastActiveB, lB >= endB { return false }

        // Trailing unmatched padding must stay within 0.5 s and overall length delta within abs(offset) + 0.5 s.
        let maxAllowedTrailingPad = max(1, Int((sampleRate * 0.5).rounded()))
        let trailingA = max(0, totalFramesA - endA)
        let trailingB = max(0, totalFramesB - endB)
        guard max(trailingA, trailingB) <= maxAllowedTrailingPad else { return false }
        guard abs(totalFramesA - totalFramesB) <= abs(chosenOffset) + maxAllowedTrailingPad else { return false }
        return true
    }

    private static func canonicalInMemorySHA256(
        left: [Float],
        right: [Float],
        frameCount: Int,
        isMono: Bool
    ) -> (hex: String, hasNonFinite: Bool) {
        var hasher = SHA256()
        let blockSize = streamChunkFrames
        let stride = isMono ? 1 : 2
        var words = [UInt32](repeating: 0, count: blockSize * stride)
        var hasNonFinite = false
        var offset = 0
        while offset < frameCount {
            let count = min(blockSize, frameCount - offset)
            if isMono {
                for i in 0..<count {
                    let raw = left[offset + i]
                    if !raw.isFinite { hasNonFinite = true }
                    words[i] = canonicalFloat(raw).bitPattern.littleEndian
                }
            } else {
                for i in 0..<count {
                    let rawL = left[offset + i]
                    let rawR = right[offset + i]
                    if !rawL.isFinite || !rawR.isFinite { hasNonFinite = true }
                    words[i * 2] = canonicalFloat(rawL).bitPattern.littleEndian
                    words[i * 2 + 1] = canonicalFloat(rawR).bitPattern.littleEndian
                }
            }
            words.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: count * stride * MemoryLayout<UInt32>.size))
            }
            offset += count
        }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), hasNonFinite)
    }

    // MARK: - In-Memory Evaluation (Unit Test Helper)

    private static func evaluateInMemoryStreams(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        sampleRateA: Double,
        channelsA: Int,
        hashA: String,
        hasNonFiniteA: Bool,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        sampleRateB: Double,
        channelsB: Int,
        hashB: String,
        hasNonFiniteB: Bool,
        alignOffset: Bool
    ) -> BinaryPCMCompareResult {
        if !sampleRateA.isFinite || sampleRateA <= 0.0 || !sampleRateB.isFinite || sampleRateB <= 0.0 {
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
                formatMismatchReason: String(localized: "Invalid sample rate"),
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        if channelsA < 1 || channelsB < 1 {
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
                formatMismatchReason: String(localized: "Invalid channel count"),
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        if abs(sampleRateA - sampleRateB) >= 1.0 {
            let reason = String(localized: "Sample rate mismatch (\(String(format: "%.0f", sampleRateA)) Hz vs \(String(format: "%.0f", sampleRateB)) Hz)")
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
            let reason = String(localized: "Channel count mismatch (\(channelsA)ch vs \(channelsB)ch)")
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
                formatMismatchReason: String(localized: "Empty audio stream"),
                wasTruncated: false,
                isWithinTolerance: false
            )
        }

        if !hasNonFiniteA && !hasNonFiniteB && frameCountA == frameCountB && hashA == hashB {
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
        let activeBoundsA = activeFrameBounds(left: leftA, right: rightA, frameCount: frameCountA, isMono: isMono)
        let activeBoundsB = activeFrameBounds(left: leftB, right: rightB, frameCount: frameCountB, isMono: isMono)

        let chosenOffset: Int
        if alignOffset {
            chosenOffset = estimateBestIntegerOffsetStereo(
                leftA: leftA,
                rightA: rightA,
                frameCountA: frameCountA,
                firstActiveA: activeBoundsA.first,
                leftB: leftB,
                rightB: rightB,
                frameCountB: frameCountB,
                firstActiveB: activeBoundsB.first,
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

        let anyNonFinite = hasNonFiniteA || hasNonFiniteB || !stats.maxDelta.isFinite
        let maxDeltaDB: Double
        if !stats.maxDelta.isFinite {
            maxDeltaDB = Double.infinity
        } else if stats.maxDelta > 1e-10 {
            maxDeltaDB = max(floorDeltaDB, 20.0 * log10(stats.maxDelta))
        } else {
            maxDeltaDB = floorDeltaDB
        }

        let isBitExact = !anyNonFinite
            && stats.comparedFrames > 0
            && frameCountA == frameCountB
            && chosenOffset == 0
            && stats.exactBitDifferingSamples == 0

        let lengthsAcceptableForTolerance = areLengthsAcceptableForTolerance(
            alignOffset: alignOffset,
            chosenOffset: chosenOffset,
            totalFramesA: frameCountA,
            totalFramesB: frameCountB,
            comparedFrames: stats.comparedFrames,
            sampleRate: sampleRateA,
            firstActiveA: activeBoundsA.first,
            lastActiveA: activeBoundsA.last,
            firstActiveB: activeBoundsB.first,
            lastActiveB: activeBoundsB.last
        )
        let isWithinTolerance = !anyNonFinite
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
        let comparedSamples: Int
        let exactBitDifferingSamples: Int
        let toleranceDifferingSamples: Int
        let maxDelta: Double
        let mse: Double
    }

    private static func activeWindowSkip(
        firstActiveA: Int?,
        firstActiveB: Int?,
        startA: Int,
        startB: Int,
        totalOverlap: Int,
        evalCap: Int
    ) -> Int {
        guard totalOverlap > evalCap else { return 0 }
        let activeInA = firstActiveA.map { max(0, $0 - startA) }
        let activeInB = firstActiveB.map { max(0, $0 - startB) }
        let earliest: Int
        switch (activeInA, activeInB) {
        case (let a?, let b?): earliest = min(a, b)
        case (let a?, nil): earliest = a
        case (nil, let b?): earliest = b
        case (nil, nil): return 0
        }
        guard earliest > 512, earliest < totalOverlap else { return 0 }
        let desired = earliest - 512
        return min(desired, max(0, totalOverlap - evalCap))
    }

    private static func isCandidateBetter(_ candidate: OffsetComparisonStats, than best: OffsetComparisonStats) -> Bool {
        guard candidate.comparedFrames > 0, candidate.comparedSamples > 0 else { return false }
        guard best.comparedFrames > 0, best.comparedSamples > 0 else { return true }
        let candRate = Double(candidate.toleranceDifferingSamples) / Double(candidate.comparedSamples)
        let bestRate = Double(best.toleranceDifferingSamples) / Double(best.comparedSamples)
        let mseImproved = candidate.mse.isFinite && (!best.mse.isFinite || candidate.mse < best.mse * 0.5)
        let strictlyBetterRate = candRate < bestRate && mseImproved
        let equalRateBetterMSE = abs(candRate - bestRate) <= 1e-12 && mseImproved
        return strictlyBetterRate || equalRateBetterMSE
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
        extraSkip: Int = 0,
        maxFramesCap: Int? = nil
    ) -> OffsetComparisonStats {
        let startA = max(0, -offset) + max(0, extraSkip)
        let startB = max(0, offset) + max(0, extraSkip)
        let available = min(frameCountA - startA, frameCountB - startB)
        guard available > 0 else {
            return OffsetComparisonStats(
                comparedFrames: 0,
                comparedSamples: 0,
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
                if !a.isFinite || !b.isFinite {
                    exactDiff += 1
                    tolDiff += 1
                    maxDelta = Double.infinity
                    sumSq = Double.infinity
                } else if a != b {
                    exactDiff += 1
                    let d = abs(Double(a) - Double(b))
                    if d > sampleTolerance { tolDiff += 1 }
                    if d > maxDelta { maxDelta = d }
                    if sumSq.isFinite { sumSq += d * d }
                }
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                comparedSamples: count,
                exactBitDifferingSamples: exactDiff,
                toleranceDifferingSamples: tolDiff,
                maxDelta: maxDelta,
                mse: sumSq / Double(count)
            )
        } else {
            for i in 0..<count {
                let aL = canonicalFloat(leftA[startA + i])
                let bL = canonicalFloat(leftB[startB + i])
                if !aL.isFinite || !bL.isFinite {
                    exactDiff += 1
                    tolDiff += 1
                    maxDelta = Double.infinity
                    sumSq = Double.infinity
                } else if aL != bL {
                    exactDiff += 1
                    let dL = abs(Double(aL) - Double(bL))
                    if dL > sampleTolerance { tolDiff += 1 }
                    if dL > maxDelta { maxDelta = dL }
                    if sumSq.isFinite { sumSq += dL * dL }
                }
                let aR = canonicalFloat(rightA[startA + i])
                let bR = canonicalFloat(rightB[startB + i])
                if !aR.isFinite || !bR.isFinite {
                    exactDiff += 1
                    tolDiff += 1
                    maxDelta = Double.infinity
                    sumSq = Double.infinity
                } else if aR != bR {
                    exactDiff += 1
                    let dR = abs(Double(aR) - Double(bR))
                    if dR > sampleTolerance { tolDiff += 1 }
                    if dR > maxDelta { maxDelta = dR }
                    if sumSq.isFinite { sumSq += dR * dR }
                }
            }
            return OffsetComparisonStats(
                comparedFrames: count,
                comparedSamples: count * 2,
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
        extraSkip: Int = 0,
        maxFramesCap: Int
    ) -> OffsetComparisonStats {
        let startA = max(0, -offset) + max(0, extraSkip)
        let startB = max(0, offset) + max(0, extraSkip)
        let available = min(a.count - startA, b.count - startB)
        guard available > 0 else {
            return OffsetComparisonStats(
                comparedFrames: 0,
                comparedSamples: 0,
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
            if !va.isFinite || !vb.isFinite {
                exactDiff += 1
                tolDiff += 1
                maxDelta = Double.infinity
                sumSq = Double.infinity
            } else if va != vb {
                exactDiff += 1
                let d = abs(Double(va) - Double(vb))
                if d > sampleTolerance { tolDiff += 1 }
                if d > maxDelta { maxDelta = d }
                if sumSq.isFinite { sumSq += d * d }
            }
        }
        return OffsetComparisonStats(
            comparedFrames: count,
            comparedSamples: count,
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
            if v.isFinite {
                e += v * v
            }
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

        let evalCap = min(max(scanA.totalFrames, scanB.totalFrames), 131_072)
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

        // 3. Onset-centered FFT refinement whenever shift is large OR leading silence pushes active audio past half the initial FFT window
        if let oA = scanA.firstActiveFrame,
           let oB = scanB.firstActiveFrame,
           (abs(coarseOffset) > 1024 || oA >= winA / 2 || oB >= winB / 2),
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

        func evaluateCandidate(_ offset: Int) throws -> OffsetComparisonStats {
            let baseStartA = max(0, -offset)
            let baseStartB = max(0, offset)
            let totalOverlap = min(scanA.totalFrames - baseStartA, scanB.totalFrames - baseStartB)
            let skip = activeWindowSkip(
                firstActiveA: scanA.firstActiveFrame,
                firstActiveB: scanB.firstActiveFrame,
                startA: baseStartA,
                startB: baseStartB,
                totalOverlap: totalOverlap,
                evalCap: evalCap
            )
            let scratchAvail = min(sigA.count - (baseStartA + skip), sigB.count - (baseStartB + skip))
            let expectedFromSkip = min(totalOverlap - skip, evalCap)
            if scratchAvail >= min(expectedFromSkip, max(1, min(minRequiredScratchOverlap, 4_096))) && scratchAvail > 0 {
                return compareMonoAtOffset(a: sigA, b: sigB, offset: offset, extraSkip: skip, maxFramesCap: evalCap)
            }
            let peek = try streamCompareAtOffset(
                urlA: urlA,
                urlB: urlB,
                totalFramesA: scanA.totalFrames,
                totalFramesB: scanB.totalFrames,
                channels: scanA.channels,
                offset: offset,
                extraSkip: skip,
                maxFramesToCompare: 16_384
            )
            return OffsetComparisonStats(
                comparedFrames: peek.comparedFrames,
                comparedSamples: peek.comparedSamples,
                exactBitDifferingSamples: peek.exactBitDifferingSamples,
                toleranceDifferingSamples: peek.toleranceDifferingSamples,
                maxDelta: peek.maxDelta,
                mse: peek.mse
            )
        }

        let stats0 = try evaluateCandidate(0)
        var bestOffset = 0
        var bestStats = stats0

        for candidate in candidates where candidate != 0 {
            let startA = max(0, -candidate)
            let startB = max(0, candidate)
            let totalOverlap = min(scanA.totalFrames - startA, scanB.totalFrames - startB)
            guard totalOverlap >= minRequiredTotalOverlap else { continue }

            let s = try evaluateCandidate(candidate)
            if isCandidateBetter(s, than: bestStats) {
                bestOffset = candidate
                bestStats = s
            }
        }

        return bestOffset
    }

    private static func activeFrameBounds(
        left: [Float],
        right: [Float],
        frameCount: Int,
        isMono: Bool,
        threshold: Float = 1e-5
    ) -> (first: Int?, last: Int?) {
        var first: Int? = nil
        var last: Int? = nil
        if isMono {
            for i in 0..<frameCount {
                let l = left[i]
                if l.isFinite && abs(l) > threshold {
                    if first == nil { first = i }
                    last = i
                }
            }
        } else {
            for i in 0..<frameCount {
                let l = left[i]
                let r = right[i]
                if (l.isFinite && abs(l) > threshold) || (r.isFinite && abs(r) > threshold) {
                    if first == nil { first = i }
                    last = i
                }
            }
        }
        return (first, last)
    }

    private static func estimateBestIntegerOffsetStereo(
        leftA: [Float],
        rightA: [Float],
        frameCountA: Int,
        firstActiveA: Int?,
        leftB: [Float],
        rightB: [Float],
        frameCountB: Int,
        firstActiveB: Int?,
        isMono: Bool
    ) -> Int {
        let minRequiredOverlap = max(1, min(frameCountA, frameCountB) / 4)
        let evalCap = min(max(frameCountA, frameCountB), 131_072)

        func evaluateCandidate(_ offset: Int) -> OffsetComparisonStats {
            let baseStartA = max(0, -offset)
            let baseStartB = max(0, offset)
            let overlap = min(frameCountA - baseStartA, frameCountB - baseStartB)
            let skip = activeWindowSkip(
                firstActiveA: firstActiveA,
                firstActiveB: firstActiveB,
                startA: baseStartA,
                startB: baseStartB,
                totalOverlap: overlap,
                evalCap: evalCap
            )
            return compareInMemoryAtOffset(
                leftA: leftA,
                rightA: rightA,
                frameCountA: frameCountA,
                leftB: leftB,
                rightB: rightB,
                frameCountB: frameCountB,
                offset: offset,
                isMono: isMono,
                extraSkip: skip,
                maxFramesCap: evalCap
            )
        }

        let stats0 = evaluateCandidate(0)

        var candidates: [Int] = [0]
        var seen: Set<Int> = [0]
        func addCandidate(_ lag: Int) {
            if !seen.contains(lag) {
                seen.insert(lag)
                candidates.append(lag)
            }
        }

        var coarseOffset = 0
        if let oA = firstActiveA, let oB = firstActiveB {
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
            let l = leftA[i].isFinite ? leftA[i] : 0.0
            let v: Float = isMono ? l : 0.5 * (l + (rightA[i].isFinite ? rightA[i] : 0.0))
            monoA[i] = v
            energyA += Double(v) * Double(v)
        }
        for i in 0..<capB {
            let l = leftB[i].isFinite ? leftB[i] : 0.0
            let v: Float = isMono ? l : 0.5 * (l + (rightB[i].isFinite ? rightB[i] : 0.0))
            monoB[i] = v
            energyB += Double(v) * Double(v)
        }
        if !isMono && (energyA <= 1e-12 || energyB <= 1e-12) {
            for i in 0..<capA { monoA[i] = leftA[i].isFinite ? leftA[i] : 0.0 }
            for i in 0..<capB { monoB[i] = leftB[i].isFinite ? leftB[i] : 0.0 }
        }

        let winA = min(capA, maxFFTCorrelationSize / 2)
        let winB = min(capB, maxFFTCorrelationSize / 2)
        if let fftLag = fftCrossCorrelationLagMono(a: monoA, startA: 0, lenA: winA, b: monoB, startB: 0, lenB: winB) {
            addCandidate(fftLag)
        }

        if let oA = firstActiveA,
           let oB = firstActiveB,
           (abs(coarseOffset) > 1024 || oA >= winA / 2 || oB >= winB / 2),
           oA < capA,
           oB < capB {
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

            let s = evaluateCandidate(candidate)
            if isCandidateBetter(s, than: bestStats) {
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
