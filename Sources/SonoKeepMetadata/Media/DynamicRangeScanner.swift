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
            self.blockFrames = max(1, Int((safeRate * DynamicRangeScanner.blockDurationSeconds).rounded()))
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

            let hasFullBlocks = !blockRMSValues[0].isEmpty
            var perChannel: [Double] = []
            perChannel.reserveCapacity(channels)

            for ch in 0..<channels {
                if hasFullBlocks {
                    perChannel.append(
                        DynamicRangeScanner.computeChannelDR(
                            blockRMSValues: blockRMSValues[ch],
                            blockPeaks: blockPeaks[ch]
                        )
                    )
                } else if framesInCurrentBlock > 0 {
                    // Fallback to whole track when duration < 3.0s (identical to analyzePCM)
                    let rms = sqrt(2.0 * (currentSumSq[ch] / Double(framesInCurrentBlock)))
                    perChannel.append(
                        DynamicRangeScanner.computeChannelDR(
                            blockRMSValues: [rms],
                            blockPeaks: [currentPeak[ch]]
                        )
                    )
                } else {
                    perChannel.append(0.0)
                }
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
        guard frameCount > 0, sampleRate > 0 else {
            return DynamicRangeResult(
                drScore: 0,
                channelDRs: Array(repeating: 0.0, count: chCount),
                peakDb: silenceFloorDb,
                rmsDb: silenceFloorDb,
                integratedLUFS: -70.0,
                peakToLoudnessRatio: 0.0
            )
        }

        var planar = Array(repeating: [Float](repeating: 0, count: frameCount), count: chCount)
        if chCount == 1 {
            planar[0] = Array(samples.prefix(frameCount))
        } else {
            for f in 0..<frameCount {
                let base = f * chCount
                for ch in 0..<chCount {
                    planar[ch][f] = samples[base + ch]
                }
            }
        }
        return analyzePCM(planarSamples: planar, sampleRate: sampleRate)
    }

    /// Analyzes planar Float32 PCM channels (`planarSamples[channel][frame]`) using the authentic
    /// Pleasurize Music Foundation / TT DR14 algorithm alongside ReplayGain 2.0 integrated LUFS & PLR.
    public static func analyzePCM(
        planarSamples: [[Float]],
        sampleRate: Double
    ) -> DynamicRangeResult {
        let chCount = planarSamples.count
        guard chCount > 0, let frameCount = planarSamples.first?.count, frameCount > 0, sampleRate > 0 else {
            return DynamicRangeResult(
                drScore: 0,
                channelDRs: [],
                peakDb: silenceFloorDb,
                rmsDb: silenceFloorDb,
                integratedLUFS: -70.0,
                peakToLoudnessRatio: 0.0
            )
        }

        let blockFrames = max(1, Int((sampleRate * blockDurationSeconds).rounded()))
        let fullBlocks = frameCount / blockFrames
        let blockCount = fullBlocks > 0 ? fullBlocks : 1

        var channelDRs: [Double] = []
        channelDRs.reserveCapacity(chCount)

        var overallMaxPeak: Double = 0.0
        var overallSumSq: Double = 0.0
        var overallSampleCount: Int = 0

        for ch in 0..<chCount {
            let chan = planarSamples[ch]
            let chanLen = min(frameCount, chan.count)
            guard chanLen > 0 else {
                channelDRs.append(0.0)
                continue
            }

            var blockRMSValues: [Double] = []
            var blockPeaks: [Double] = []
            blockRMSValues.reserveCapacity(blockCount)
            blockPeaks.reserveCapacity(blockCount)

            if fullBlocks > 0 {
                for b in 0..<fullBlocks {
                    let start = b * blockFrames
                    let end = min(chanLen, start + blockFrames)
                    guard end > start else { continue }
                    let (rms, peak, sumSq) = measureBlock(chan, start: start, end: end)
                    blockRMSValues.append(rms)
                    blockPeaks.append(peak)
                    overallSumSq += sumSq
                    overallSampleCount += (end - start)
                    if peak > overallMaxPeak { overallMaxPeak = peak }
                }
                // Include tail in overall track peak/RMS stats even when excluded from 3.0s DR blocks
                let tailStart = fullBlocks * blockFrames
                if tailStart < chanLen {
                    let (_, tailPeak, tailSumSq) = measureBlock(chan, start: tailStart, end: chanLen)
                    overallSumSq += tailSumSq
                    overallSampleCount += (chanLen - tailStart)
                    if tailPeak > overallMaxPeak { overallMaxPeak = tailPeak }
                }
            } else {
                // Fallback to whole track when duration < 3.0s
                let (rms, peak, sumSq) = measureBlock(chan, start: 0, end: chanLen)
                blockRMSValues.append(rms)
                blockPeaks.append(peak)
                overallSumSq += sumSq
                overallSampleCount += chanLen
                if peak > overallMaxPeak { overallMaxPeak = peak }
            }

            let chDR = computeChannelDR(blockRMSValues: blockRMSValues, blockPeaks: blockPeaks)
            channelDRs.append(chDR)
        }

        // Average channel DRs and round to nearest non-negative Int
        let meanChannelDR = channelDRs.isEmpty ? 0.0 : (channelDRs.reduce(0.0, +) / Double(channelDRs.count))
        let drScore = max(0, Int(meanChannelDR.rounded()))

        // Overall peak dBFS and overall AES-17 RMS dBFS (sqrt(2 * mean(x^2)))
        let peakDb = linearToDb(overallMaxPeak)
        let overallRMSLinear = overallSampleCount > 0
            ? sqrt(2.0 * (overallSumSq / Double(overallSampleCount)))
            : 0.0
        let rmsDb = linearToDb(overallRMSLinear)

        // ITU-R BS.1770-4 Integrated LUFS & Peak-to-Loudness Ratio (PLR = peakDb - integratedLUFS)
        let rg = ReplayGainScanner.analyzePCM(samples: planarSamples, sampleRate: sampleRate)
        let integratedLUFS = rg.integratedLUFS.isFinite ? rg.integratedLUFS : -70.0
        let plr: Double
        if overallMaxPeak > silenceFloorLinear {
            plr = peakDb - integratedLUFS
        } else {
            plr = 0.0
        }

        return DynamicRangeResult(
            drScore: drScore,
            channelDRs: channelDRs.map { roundToTwoDecimals($0) },
            peakDb: roundToTwoDecimals(peakDb),
            rmsDb: roundToTwoDecimals(rmsDb),
            integratedLUFS: roundToTwoDecimals(integratedLUFS),
            peakToLoudnessRatio: roundToTwoDecimals(plr)
        )
    }

    // MARK: - File & Album Scanning

    /// Decodes an audio file on disk (native CoreAudio `ExtAudioFile` with `ffmpeg` fallback)
    /// and computes its TT DR14 dynamic range score, peak/RMS levels, integrated LUFS, and PLR.
    public static func scanTrack(at url: URL) async throws -> DynamicRangeResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let (channels, sampleRate) = try ReplayGainScanner.decodePlanarFloatPCM(from: url)
        return analyzePCM(planarSamples: channels, sampleRate: sampleRate)
    }

    /// Scans all tracks in an album and computes per-track DR14/PLR results, official album DR score
    /// (mean track DR rounded to `Int`), and mean album PLR.
    public static func scanAlbum(tracks: [Track]) async throws -> AlbumDynamicRangeResult {
        var trackResults: [UUID: DynamicRangeResult] = [:]
        var unroundedTrackDRs: [Double] = []
        var plrValues: [Double] = []

        for track in tracks {
            let url = URL(fileURLWithPath: track.filePath)
            let result = try await scanTrack(at: url)
            trackResults[track.id] = result

            let trackMeanDR: Double
            if !result.channelDRs.isEmpty {
                trackMeanDR = result.channelDRs.reduce(0.0, +) / Double(result.channelDRs.count)
            } else {
                trackMeanDR = Double(result.drScore)
            }
            unroundedTrackDRs.append(trackMeanDR)
            plrValues.append(result.peakToLoudnessRatio)
        }

        let albumDR: Int
        if unroundedTrackDRs.isEmpty {
            albumDR = 0
        } else {
            let meanDR = unroundedTrackDRs.reduce(0.0, +) / Double(unroundedTrackDRs.count)
            albumDR = max(0, Int(meanDR.rounded()))
        }

        let avgPLR: Double
        if plrValues.isEmpty {
            avgPLR = 0.0
        } else {
            avgPLR = roundToTwoDecimals(plrValues.reduce(0.0, +) / Double(plrValues.count))
        }

        return AlbumDynamicRangeResult(
            albumDR: albumDR,
            trackResults: trackResults,
            averagePLR: avgPLR
        )
    }

    // MARK: - Internal DR14 Computation Helpers

    private static func measureBlock(
        _ samples: [Float],
        start: Int,
        end: Int
    ) -> (rms: Double, peak: Double, sumSq: Double) {
        let count = end - start
        guard count > 0 else { return (0.0, 0.0, 0.0) }

        var sumSq: Double = 0.0
        var peak: Double = 0.0

        samples.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for i in start..<end {
                let x = Double(ptr[i])
                let ax = abs(x)
                if ax > peak { peak = ax }
                sumSq += x * x
            }
        }

        // AES-17 / Pleasurize DR14 RMS: sqrt(2 * mean(x^2)) so a full-scale sine wave measures DR0
        let rms = sqrt(2.0 * (sumSq / Double(count)))
        return (rms, peak, sumSq)
    }

    private static func computeChannelDR(blockRMSValues: [Double], blockPeaks: [Double]) -> Double {
        guard !blockRMSValues.isEmpty, !blockPeaks.isEmpty else { return 0.0 }

        // Sort block RMS values descending and take quadratic mean (RMS) of the loudest 20% blocks
        let sortedRMS = blockRMSValues.sorted(by: >)
        let topCount = max(1, Int((Double(sortedRMS.count) * 0.20).rounded(.down)))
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
