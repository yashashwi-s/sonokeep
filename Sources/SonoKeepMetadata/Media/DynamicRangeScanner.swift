import Foundation
import SonoKeepCore

public struct DynamicRangeResult: Codable, Sendable, Hashable {
    public var drScore: Int
    public var channelDRs: [Double]
    public var peakDb: Double
    public var rmsDb: Double
    public var integratedLUFS: Double
    public var peakToLoudnessRatio: Double

    public init(
        drScore: Int,
        channelDRs: [Double],
        peakDb: Double,
        rmsDb: Double,
        integratedLUFS: Double,
        peakToLoudnessRatio: Double
    ) {
        self.drScore = drScore
        self.channelDRs = channelDRs
        self.peakDb = peakDb
        self.rmsDb = rmsDb
        self.integratedLUFS = integratedLUFS
        self.peakToLoudnessRatio = peakToLoudnessRatio
    }
}

extension DynamicRangeResult {
    static func silent(channels: Int) -> DynamicRangeResult {
        DynamicRangeResult(
            drScore: 0,
            channelDRs: Array(repeating: 0.0, count: channels),
            peakDb: -120.0,
            rmsDb: -120.0,
            integratedLUFS: -70.0,
            peakToLoudnessRatio: 0.0
        )
    }
}

public struct AlbumDynamicRangeResult: Codable, Sendable, Hashable {
    public var albumDR: Int
    public var trackResults: [UUID: DynamicRangeResult]
    public var averagePLR: Double

    public init(
        albumDR: Int,
        trackResults: [UUID: DynamicRangeResult],
        averagePLR: Double
    ) {
        self.albumDR = albumDR
        self.trackResults = trackResults
        self.averagePLR = averagePLR
    }
}

public enum DynamicRangeScanner {

    /// Standard Pleasurize Music Foundation / TT DR14 block duration (3.0 seconds).
    public static let blockDurationSeconds: Double = 3.0
    private static let silenceFloorLinear: Double = 1e-12

    /// The TT meter counts 44,160 samples as a second of 44.1 kHz audio, so its blocks there are 132,480 frames long.
    static func blockFrames(sampleRate: Double) -> Int {
        let framesPerSecond = sampleRate == 44_100 ? 44_160 : sampleRate
        return max(1, Int(clamped: (framesPerSecond * blockDurationSeconds).rounded()))
    }
    private static let silenceFloorDb: Double = -120.0

    /// Constant-memory streaming Pleasurize Music Foundation / TT DR14 accumulator.
    ///
    /// Stores only per-3-second-block AES-17 RMS and peak scalars per channel (never buffers raw PCM),
    /// implementing the exact same TT DR14 math as `DynamicRangeScanner.analyzePCM`.
    public struct StreamingAccumulator: Sendable {
        public let sampleRate: Double
        public let channels: Int
        public let blockFrames: Int
        public private(set) var totalFrames: Int64 = 0

        private var blockRMSValues: [[Double]]
        private var blockPeaks: [[Double]]
        private var currentSumSq: [Double]
        private var currentPeak: [Double]
        private var framesInCurrentBlock: Int = 0

        public init(sampleRate: Double, channels: Int) {
            let safeRate = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 44_100.0
            let chCount = max(1, channels)
            self.sampleRate = safeRate
            self.channels = chCount
            self.blockFrames = DynamicRangeScanner.blockFrames(sampleRate: safeRate)
            self.blockRMSValues = Array(repeating: [], count: chCount)
            self.blockPeaks = Array(repeating: [], count: chCount)
            self.currentSumSq = Array(repeating: 0.0, count: chCount)
            self.currentPeak = Array(repeating: 0.0, count: chCount)
        }

        /// Feeds interleaved Float32 PCM frames (`frameCount * channels` samples).
        public mutating func consumeInterleaved(_ samples: UnsafeBufferPointer<Float>, frameCount: Int) {
            guard frameCount > 0, let base = samples.baseAddress else { return }
            let safeFrames = min(frameCount, samples.count / channels)
            guard safeFrames > 0 else { return }

            let chCount = channels
            let targetBlock = blockFrames

            if chCount == 2 {
                var sumSq0 = currentSumSq[0]
                var sumSq1 = currentSumSq[1]
                var peak0 = currentPeak[0]
                var peak1 = currentPeak[1]
                var inBlock = framesInCurrentBlock

                for f in 0..<safeFrames {
                    let idx = f * 2
                    let raw0 = base[idx]
                    let raw1 = base[idx + 1]
                    let x0 = raw0.isFinite ? Double(raw0) : 0.0
                    let x1 = raw1.isFinite ? Double(raw1) : 0.0
                    let ax0 = abs(x0)
                    let ax1 = abs(x1)
                    if ax0 > peak0 { peak0 = ax0 }
                    if ax1 > peak1 { peak1 = ax1 }
                    sumSq0 += x0 * x0
                    sumSq1 += x1 * x1
                    inBlock += 1

                    if inBlock == targetBlock {
                        let invFrames = 2.0 / Double(targetBlock)
                        blockRMSValues[0].append(sqrt(sumSq0 * invFrames))
                        blockPeaks[0].append(peak0)
                        blockRMSValues[1].append(sqrt(sumSq1 * invFrames))
                        blockPeaks[1].append(peak1)
                        sumSq0 = 0.0
                        sumSq1 = 0.0
                        peak0 = 0.0
                        peak1 = 0.0
                        inBlock = 0
                    }
                }

                currentSumSq[0] = sumSq0
                currentSumSq[1] = sumSq1
                currentPeak[0] = peak0
                currentPeak[1] = peak1
                framesInCurrentBlock = inBlock
                totalFrames += Int64(safeFrames)
                return
            }

            if chCount == 1 {
                var sumSq0 = currentSumSq[0]
                var peak0 = currentPeak[0]
                var inBlock = framesInCurrentBlock

                for f in 0..<safeFrames {
                    let raw0 = base[f]
                    let x0 = raw0.isFinite ? Double(raw0) : 0.0
                    let ax0 = abs(x0)
                    if ax0 > peak0 { peak0 = ax0 }
                    sumSq0 += x0 * x0
                    inBlock += 1

                    if inBlock == targetBlock {
                        let invFrames = 2.0 / Double(targetBlock)
                        blockRMSValues[0].append(sqrt(sumSq0 * invFrames))
                        blockPeaks[0].append(peak0)
                        sumSq0 = 0.0
                        peak0 = 0.0
                        inBlock = 0
                    }
                }

                currentSumSq[0] = sumSq0
                currentPeak[0] = peak0
                framesInCurrentBlock = inBlock
                totalFrames += Int64(safeFrames)
                return
            }

            for f in 0..<safeFrames {
                let baseIdx = f * chCount
                for ch in 0..<chCount {
                    let raw = base[baseIdx + ch]
                    let x = raw.isFinite ? Double(raw) : 0.0
                    let ax = abs(x)
                    if ax > currentPeak[ch] { currentPeak[ch] = ax }
                    currentSumSq[ch] += x * x
                }
                framesInCurrentBlock += 1

                if framesInCurrentBlock == targetBlock {
                    flushFullBlock()
                }
            }
            totalFrames += Int64(safeFrames)
        }

        /// Convenience overload for an interleaved Float32 array.
        public mutating func consumeInterleaved(_ samples: [Float]) {
            let frames = samples.count / channels
            guard frames > 0 else { return }
            samples.withUnsafeBufferPointer { buf in
                consumeInterleaved(buf, frameCount: frames)
            }
        }

        /// Feeds planar Float32 PCM chunks (`planarSamples[channel][frame]`).
        public mutating func consumePlanar(_ planarSamples: [[Float]]) {
            guard !planarSamples.isEmpty else { return }
            let chCount = min(channels, planarSamples.count)
            guard chCount > 0 else { return }
            var frameCount = Int.max
            for ch in 0..<chCount {
                frameCount = min(frameCount, planarSamples[ch].count)
            }
            guard frameCount > 0, frameCount != Int.max else { return }

            let targetBlock = blockFrames
            for f in 0..<frameCount {
                for ch in 0..<chCount {
                    let raw = planarSamples[ch][f]
                    let x = raw.isFinite ? Double(raw) : 0.0
                    let ax = abs(x)
                    if ax > currentPeak[ch] { currentPeak[ch] = ax }
                    currentSumSq[ch] += x * x
                }
                framesInCurrentBlock += 1
                if framesInCurrentBlock == targetBlock {
                    flushFullBlock()
                }
            }
            totalFrames += Int64(frameCount)
        }

        /// Feeds stereo planar Float32 buffers.
        public mutating func consumePlanar(
            left: UnsafeBufferPointer<Float>,
            right: UnsafeBufferPointer<Float>,
            frameCount: Int
        ) {
            let safeFrames = min(frameCount, min(left.count, right.count))
            guard safeFrames > 0, let lBase = left.baseAddress, let rBase = right.baseAddress else { return }

            let targetBlock = blockFrames
            if channels >= 2 {
                var sumSq0 = currentSumSq[0]
                var sumSq1 = currentSumSq[1]
                var peak0 = currentPeak[0]
                var peak1 = currentPeak[1]
                var inBlock = framesInCurrentBlock

                for f in 0..<safeFrames {
                    let raw0 = lBase[f]
                    let raw1 = rBase[f]
                    let x0 = raw0.isFinite ? Double(raw0) : 0.0
                    let x1 = raw1.isFinite ? Double(raw1) : 0.0
                    let ax0 = abs(x0)
                    let ax1 = abs(x1)
                    if ax0 > peak0 { peak0 = ax0 }
                    if ax1 > peak1 { peak1 = ax1 }
                    sumSq0 += x0 * x0
                    sumSq1 += x1 * x1
                    inBlock += 1

                    if inBlock == targetBlock {
                        let invFrames = 2.0 / Double(targetBlock)
                        blockRMSValues[0].append(sqrt(sumSq0 * invFrames))
                        blockPeaks[0].append(peak0)
                        blockRMSValues[1].append(sqrt(sumSq1 * invFrames))
                        blockPeaks[1].append(peak1)
                        for ch in 2..<channels {
                            blockRMSValues[ch].append(sqrt(currentSumSq[ch] * invFrames))
                            blockPeaks[ch].append(currentPeak[ch])
                            currentSumSq[ch] = 0.0
                            currentPeak[ch] = 0.0
                        }
                        sumSq0 = 0.0
                        sumSq1 = 0.0
                        peak0 = 0.0
                        peak1 = 0.0
                        inBlock = 0
                    }
                }

                currentSumSq[0] = sumSq0
                currentSumSq[1] = sumSq1
                currentPeak[0] = peak0
                currentPeak[1] = peak1
                framesInCurrentBlock = inBlock
                totalFrames += Int64(safeFrames)
            } else {
                consumeInterleaved(left, frameCount: safeFrames)
            }
        }

        /// Finalizes and returns the mean TT DR14 score and per-channel DR values.
        public func finalize() -> (dr: Double, perChannelDR: [Double]) {
            guard totalFrames > 0 else {
                return (0.0, Array(repeating: 0.0, count: channels))
            }

            // What is left after the last full block counts as a block of its own, as in the TT meter.
            let perChannel = (0..<channels).map { ch in
                guard framesInCurrentBlock > 0 else {
                    return DynamicRangeScanner.computeChannelDR(blockRMSValues: blockRMSValues[ch], blockPeaks: blockPeaks[ch])
                }
                let rms = sqrt(2.0 * currentSumSq[ch] / Double(framesInCurrentBlock))
                return DynamicRangeScanner.computeChannelDR(
                    blockRMSValues: blockRMSValues[ch] + [rms],
                    blockPeaks: blockPeaks[ch] + [currentPeak[ch]]
                )
            }

            let meanDR = perChannel.isEmpty ? 0.0 : (perChannel.reduce(0.0, +) / Double(perChannel.count))
            return (max(0.0, meanDR.isFinite ? meanDR : 0.0), perChannel)
        }

        private mutating func flushFullBlock() {
            let invFrames = 2.0 / Double(blockFrames)
            for ch in 0..<channels {
                blockRMSValues[ch].append(sqrt(currentSumSq[ch] * invFrames))
                blockPeaks[ch].append(currentPeak[ch])
                currentSumSq[ch] = 0.0
                currentPeak[ch] = 0.0
            }
            framesInCurrentBlock = 0
        }
    }

    /// Alias for `StreamingAccumulator`.
    public typealias Accumulator = StreamingAccumulator

    // MARK: - PCM Analysis (Pleasurize Music Foundation / TT DR14 + EBU R128 PLR)

    /// Analyzes interleaved Float32 PCM samples and returns the TT DR14 score, per-channel DR values,
    /// peak dBFS, AES-17 RMS dBFS, ITU-R BS.1770-4 integrated LUFS, and Peak-to-Loudness Ratio (PLR).
    public static func analyzePCM(
        samples: [Float],
        sampleRate: Double,
        channels: Int
    ) -> DynamicRangeResult {
        let chCount = max(1, channels)
        let frameCount = samples.count / chCount
        guard frameCount > 0, sampleRate > 0 else { return .silent(channels: chCount) }
        var levels = LevelAccumulator(sampleRate: sampleRate, channels: chCount)
        samples.withUnsafeBufferPointer { buffer in
            var start = 0
            while start < frameCount {
                let count = min(16_384, frameCount - start)
                levels.consume(buffer.baseAddress! + start * chCount, frameCount: count)
                start += count
            }
        }
        return levels.finish()
    }

    /// Analyzes planar Float32 PCM channels (`planarSamples[channel][frame]`) using the authentic
    /// Pleasurize Music Foundation / TT DR14 algorithm alongside ReplayGain 2.0 integrated LUFS & PLR.
    public static func analyzePCM(
        planarSamples: [[Float]],
        sampleRate: Double
    ) -> DynamicRangeResult {
        let chCount = planarSamples.count
        guard chCount > 0, let frameCount = planarSamples.first?.count, frameCount > 0, sampleRate > 0 else {
            return .silent(channels: chCount)
        }
        var levels = LevelAccumulator(sampleRate: sampleRate, channels: chCount)
        let chunkFrames = min(16_384, frameCount)
        var interleaved = [Float](repeating: 0, count: chunkFrames * chCount)
        var start = 0
        while start < frameCount {
            let count = min(chunkFrames, frameCount - start)
            for ch in 0..<chCount {
                let source = planarSamples[ch]
                for f in 0..<count {
                    interleaved[f * chCount + ch] = start + f < source.count ? source[start + f] : 0
                }
            }
            interleaved.withUnsafeBufferPointer { levels.consume($0.baseAddress!, frameCount: count) }
            start += count
        }
        return levels.finish()
    }

    /// Everything a dynamic-range result needs, measured as the audio is decoded.
    private struct LevelAccumulator {
        private var dynamics: StreamingAccumulator
        private var loudness: ReplayGainScanner.LoudnessAccumulator
        private let channels: Int
        private var sumOfSquares = 0.0
        private var peak = 0.0
        private var sampleCount = 0

        init(sampleRate: Double, channels: Int) {
            self.channels = max(1, channels)
            dynamics = StreamingAccumulator(sampleRate: sampleRate, channels: channels)
            loudness = ReplayGainScanner.LoudnessAccumulator(sampleRate: sampleRate, channels: channels)
        }

        mutating func consume(_ samples: UnsafePointer<Float>, frameCount: Int) {
            let count = frameCount * channels
            dynamics.consumeInterleaved(UnsafeBufferPointer(start: samples, count: count), frameCount: frameCount)
            loudness.consumeInterleaved(samples, frameCount: frameCount)
            for i in 0..<count where samples[i].isFinite {
                let x = Double(samples[i])
                sumOfSquares += x * x
                peak = max(peak, abs(x))
            }
            sampleCount += count
        }

        func finish() -> DynamicRangeResult { finishWithBlocks().result }

        /// The blocks are what `ReplayGainScanner.albumLUFS` needs of each song.
        func finishWithBlocks() -> (result: DynamicRangeResult, loudnessBlocks: [Double]) {
            guard sampleCount > 0 else { return (.silent(channels: channels), []) }
            let dynamicRange = dynamics.finalize()
            let peakDb = linearToDb(peak)
            // AES-17 RMS, sqrt(2 * mean(x^2)): a full-scale sine reads 0 dBFS.
            let rmsDb = linearToDb(sqrt(2.0 * sumOfSquares / Double(sampleCount)))
            let blocks = loudness.finish()
            let measured = blocks.trackResult.integratedLUFS
            let integratedLUFS = measured.isFinite ? measured : -70.0
            let result = DynamicRangeResult(
                drScore: max(0, Int(clamped: dynamicRange.dr.rounded())),
                channelDRs: dynamicRange.perChannelDR.map(roundToTwoDecimals),
                peakDb: roundToTwoDecimals(peakDb),
                rmsDb: roundToTwoDecimals(rmsDb),
                integratedLUFS: roundToTwoDecimals(integratedLUFS),
                peakToLoudnessRatio: peak > silenceFloorLinear ? roundToTwoDecimals(peakDb - integratedLUFS) : 0.0
            )
            return (result, blocks.blockEnergies)
        }
    }

    // MARK: - File & Album Scanning

    /// Decodes an audio file on disk (native CoreAudio `ExtAudioFile` with `ffmpeg` fallback)
    /// and computes its TT DR14 dynamic range score, peak/RMS levels, integrated LUFS, and PLR.
    /// A song of a CUE album is only the part of the file between its two times.
    public static func scanTrack(
        at url: URL, startSeconds: Double? = nil, endSeconds: Double? = nil
    ) async throws -> DynamicRangeResult {
        try await scanAlbumTrack(at: url, startSeconds: startSeconds, endSeconds: endSeconds).result
    }

    /// The same for a song of an album, with its loudness blocks for `ReplayGainScanner.albumLUFS`.
    public static func scanAlbumTrack(
        at url: URL, startSeconds: Double? = nil, endSeconds: Double? = nil
    ) async throws -> (result: DynamicRangeResult, loudnessBlocks: [Double]) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        var levels: LevelAccumulator?
        try ReplayGainScanner.streamInterleavedPCM(
            from: url, startSeconds: startSeconds, endSeconds: endSeconds
        ) { samples, frameCount, channels, sampleRate in
            if levels == nil { levels = LevelAccumulator(sampleRate: sampleRate, channels: channels) }
            levels!.consume(samples, frameCount: frameCount)
        }
        return levels?.finishWithBlocks() ?? (.silent(channels: 0), [])
    }

    /// Scans all tracks in an album and computes per-track DR14/PLR results, official album DR score
    /// (mean of the whole-number track scores, as the TT meter's log shows it), and mean album PLR.
    public static func scanAlbum(tracks: [Track]) async throws -> AlbumDynamicRangeResult {
        var trackResults: [UUID: DynamicRangeResult] = [:]
        var trackScores: [Int] = []
        var plrValues: [Double] = []

        for track in tracks {
            let url = URL(fileURLWithPath: track.filePath)
            let result = try await scanTrack(at: url, startSeconds: track.cueStartSeconds, endSeconds: track.cueEndSeconds)
            trackResults[track.id] = result

            trackScores.append(result.drScore)
            plrValues.append(result.peakToLoudnessRatio)
        }

        let avgPLR: Double
        if plrValues.isEmpty {
            avgPLR = 0.0
        } else {
            avgPLR = roundToTwoDecimals(plrValues.reduce(0.0, +) / Double(plrValues.count))
        }

        return AlbumDynamicRangeResult(
            albumDR: albumScore(of: trackScores),
            trackResults: trackResults,
            averagePLR: avgPLR
        )
    }

    // MARK: - Internal DR14 Computation Helpers

    /// The album score of the TT meter: the mean of its tracks' whole-number scores, rounded again.
    static func albumScore(of trackScores: [Int]) -> Int {
        guard !trackScores.isEmpty else { return 0 }
        return Int((Double(trackScores.reduce(0, +)) / Double(trackScores.count)).rounded())
    }

    private static func computeChannelDR(blockRMSValues: [Double], blockPeaks: [Double]) -> Double {
        guard !blockRMSValues.isEmpty, !blockPeaks.isEmpty else { return 0.0 }

        // Sort block RMS values descending and take quadratic mean (RMS) of the loudest 20% blocks
        let sortedRMS = blockRMSValues.sorted(by: >)
        let topCount = max(1, Int(clamped: (Double(sortedRMS.count) * 0.20).rounded(.down)))
        var topSumSq: Double = 0.0
        for i in 0..<topCount {
            topSumSq += sortedRMS[i] * sortedRMS[i]
        }
        let rmsTop20 = sqrt(topSumSq / Double(topCount))

        // Sort block peaks descending and select 2nd-highest peak (rejects single transient pops)
        // or highest peak if < 2 blocks exist
        let sortedPeaks = blockPeaks.sorted(by: >)
        let refPeak = sortedPeaks.count >= 2 ? sortedPeaks[1] : sortedPeaks[0]

        guard refPeak > silenceFloorLinear, rmsTop20 > silenceFloorLinear else {
            return 0.0
        }

        let peakDb = 20.0 * log10(refPeak)
        let rmsTop20Db = 20.0 * log10(rmsTop20)
        return max(0.0, peakDb - rmsTop20Db)
    }

    private static func linearToDb(_ value: Double) -> Double {
        guard value > silenceFloorLinear else { return silenceFloorDb }
        let db = 20.0 * log10(value)
        return db.isFinite ? max(silenceFloorDb, db) : silenceFloorDb
    }

    private static func roundToTwoDecimals(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return (value * 100.0).rounded() / 100.0
    }
}
