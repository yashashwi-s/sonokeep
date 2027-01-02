#if os(iOS)
import Foundation
import AVFoundation
import AudioToolbox
import os
import SonoKeepCore
import SonoKeepMetadata

/// Describes a sample-accurate transition or loop wrap inside `MobileGaplessDecoderStream`.
public struct MobileGaplessTransition: Sendable, Equatable {
    public let frameOffsetInBlock: Int
    public let finishedTrack: Track
    public let nextTrack: Track
    public let nextFormat: DecodedAudioFormat
    public let wasCrossfaded: Bool
    public let isLoopWrap: Bool
    public let loopTargetSeconds: Double
    public let nextStartSeconds: Double

    public init(
        frameOffsetInBlock: Int,
        finishedTrack: Track,
        nextTrack: Track,
        nextFormat: DecodedAudioFormat,
        wasCrossfaded: Bool,
        isLoopWrap: Bool = false,
        loopTargetSeconds: Double = 0.0,
        nextStartSeconds: Double = 0.0
    ) {
        self.frameOffsetInBlock = frameOffsetInBlock
        self.finishedTrack = finishedTrack
        self.nextTrack = nextTrack
        self.nextFormat = nextFormat
        self.wasCrossfaded = wasCrossfaded
        self.isLoopWrap = isLoopWrap
        self.loopTargetSeconds = loopTargetSeconds
        self.nextStartSeconds = nextStartSeconds
    }
}

/// Real-time format & output route snapshot emitted by `MobileAudioEngine`.
public struct MobileEngineFormatSnapshot: Sendable, Equatable {
    public let codecName: String
    public let bitDepth: Int
    public let sampleRateHz: Int
    /// The rate the decoder delivers: the file's own, for DSD the rate of the PCM made from it. 0 while unknown.
    public let decodedSampleRateHz: Double
    /// The file holds floating-point samples.
    public let isFloatingPoint: Bool
    public let channels: Int
    public let outputSampleRateHz: Double
    public let audioSessionSampleRateHz: Double
    public let replayGainDB: Double?
    public let isDSDSource: Bool
    public let dsdRateLabel: String?
    public let activeDSPStages: [String]

    public init(
        codecName: String = "",
        bitDepth: Int = 0,
        sampleRateHz: Int = 0,
        decodedSampleRateHz: Double = 0,
        isFloatingPoint: Bool = false,
        channels: Int = 2,
        outputSampleRateHz: Double = 48_000.0,
        audioSessionSampleRateHz: Double = 48_000.0,
        replayGainDB: Double? = nil,
        isDSDSource: Bool = false,
        dsdRateLabel: String? = nil,
        activeDSPStages: [String] = []
    ) {
        self.codecName = codecName
        self.bitDepth = bitDepth
        self.sampleRateHz = sampleRateHz
        self.decodedSampleRateHz = decodedSampleRateHz
        self.isFloatingPoint = isFloatingPoint
        self.channels = channels
        self.outputSampleRateHz = outputSampleRateHz
        self.audioSessionSampleRateHz = audioSessionSampleRateHz
        self.replayGainDB = replayGainDB
        self.isDSDSource = isDSDSource
        self.dsdRateLabel = dsdRateLabel
        self.activeDSPStages = activeDSPStages
    }
}

/// Pull-based gapless & optional smart-crossfade decoder stream for iOS/iPadOS.
///
/// Pre-opens the next track ahead of EOF and splices PCM frames continuously into the output stream
/// with zero sample gap on gapless transitions, or equal-power overlap when crossfade is enabled
/// for non-consecutive tracks.
public final class MobileGaplessDecoderStream: @unchecked Sendable {
    private let lock = NSLock()
    public let outputSampleRate: Double

    private var primaryTrack: Track
    private var primaryDecoder: any PCMStreamDecoder
    private var primaryResampler: StreamingStereoResampler
    private var primaryAccessRelease: (() -> Void)?
    private var primaryOutputFramesProduced: Int64 = 0

    private var nextTrack: Track?
    private var nextDecoder: (any PCMStreamDecoder)?
    private var nextResampler: StreamingStereoResampler?
    private var nextAccessRelease: (() -> Void)?
    private var nextTransitionPlan: SweetFadePlan?
    private var nextStartFrame: Int64 = 0

    private var crossfadeEnabled: Bool
    private var crossfadeDurationSeconds: Double
    /// What the switch and the slider of the app say. A planned fade between two songs may differ from it.
    private var chosenCrossfade: (enabled: Bool, seconds: Double)
    private var crossfadeActive: Bool = false
    private var crossfadeFramesTotal: Int64 = 0
    private var crossfadeFramesElapsed: Int64 = 0
    /// `ReplayGainProcessor.crossfadeScale` for the two songs. Set by the engine before the first read.
    var crossfadeScaleProvider: (@Sendable (_ current: Track, _ next: Track, _ channels: (from: Int, to: Int)) -> Float)?
    private var crossfadeNextScale: Float = 1.0

    private var stopAtEndOfCurrentTrack: Bool = false
    private var endOfTrackFadeOutSeconds: Double = 0.0
    /// Where the fade at the end of the song began, and what the last frame was turned down to.
    private var endFadeStartFrame: Int64?
    private var endFadeGain: Float = 1.0

    // Sample-accurate B-exclusive practice loop bounds in primary decoder frames (resolved once including CUE bounds)
    private var loopStartFrame: Int64?
    private var loopEndFrame: Int64?
    private var loopStartSeconds: Double = 0.0
    private var loopSeam = LoopSeam()
    /// The next song is being converted already, but its first frame has not been returned yet. See `framesUntilNextSong`.
    private var pendingJoin: (finished: Track, startSeconds: Double)?

    // Bounded scratch buffers for crossfade overlap blending (~32 KB total)
    private var scratchPrimaryL: [Float] = []
    private var scratchPrimaryR: [Float] = []
    private var scratchNextL: [Float] = []
    private var scratchNextR: [Float] = []

    public init(
        track: Track,
        decoder: any PCMStreamDecoder,
        outputSampleRate: Double,
        crossfadeEnabled: Bool = false,
        crossfadeDurationSeconds: Double = 4.0,
        primaryAccessRelease: (() -> Void)? = nil
    ) {
        self.outputSampleRate = max(8_000.0, outputSampleRate)
        self.primaryTrack = track
        self.primaryDecoder = decoder
        self.primaryAccessRelease = primaryAccessRelease
        self.primaryResampler = StreamingStereoResampler(
            inputRate: decoder.format.sampleRate,
            outputRate: self.outputSampleRate
        )
        self.crossfadeEnabled = crossfadeEnabled
        self.crossfadeDurationSeconds = max(0.0, min(12.0, crossfadeDurationSeconds))
        self.chosenCrossfade = (crossfadeEnabled, crossfadeDurationSeconds)
        // A song that goes on from its middle is opened there. The fade at its end is measured from its beginning.
        self.primaryOutputFramesProduced = outputFrames(of: decoder.currentFrame, in: decoder)
    }

    private func outputFrames(of frame: Int64, in decoder: any PCMStreamDecoder) -> Int64 {
        Int64(clamped: (Double(frame) / max(1.0, decoder.format.sampleRate) * outputSampleRate).rounded())
    }

    /// The file is gone, and much of the song was never read. Some decoders (AAC, Ogg, WavPack) report a drive that
    /// went away as the end of the song, and the next one would begin as if this one had been heard.
    private var primaryFileWentAway: Bool {
        let total = primaryDecoder.format.totalFrames
        guard total > 0 else { return false }
        let missing = outputFrames(of: total, in: primaryDecoder) - primaryOutputFramesProduced
        guard Double(missing) >= 15.0 * outputSampleRate else { return false }
        return !FileManager.default.fileExists(atPath: primaryTrack.filePath)
    }

    public var currentTrack: Track {
        lock.lock()
        defer { lock.unlock() }
        return primaryTrack
    }

    /// The file has another place now. It is open already, so only the path changes.
    func songFileDidMove(from oldPath: String, to newPath: String) {
        lock.lock()
        defer { lock.unlock() }
        if primaryTrack.filePath == oldPath { primaryTrack.filePath = newPath }
        if nextTrack?.filePath == oldPath { nextTrack?.filePath = newPath }
    }

    public var currentFormat: DecodedAudioFormat {
        lock.lock()
        defer { lock.unlock() }
        return primaryDecoder.format
    }

    public var currentTrackDurationSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        let decDur = primaryDecoder.format.durationSeconds
        return decDur > 0 ? decDur : primaryTrack.effectiveDurationSeconds
    }

    /// The song to follow was changed while two songs were mixed already, or it has begun here. After a jump back it has to
    /// be asked for again.
    private var hasOutdatedNextSong = false
    var isNextSongOutdated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasOutdatedNextSong
    }

    public var preloadedNextTrack: Track? {
        lock.lock()
        defer { lock.unlock() }
        return nextTrack
    }

    public func updateCrossfade(enabled: Bool, durationSeconds: Double) {
        lock.lock()
        chosenCrossfade = (enabled, durationSeconds)
        crossfadeEnabled = enabled
        crossfadeDurationSeconds = max(0.0, min(12.0, durationSeconds))
        lock.unlock()
    }

    /// For the next song: what was chosen, used as soon as that song is open.
    func chooseCrossfade(enabled: Bool, durationSeconds: Double) {
        lock.lock()
        chosenCrossfade = (enabled, durationSeconds)
        lock.unlock()
    }

    /// The next song is open. Without a fade planned for these two songs, what is chosen now counts and not what was chosen
    /// when it began to open: crossfade may have been switched off meanwhile.
    func applyCrossfade(planned: (enabled: Bool, seconds: Double)? = nil) {
        lock.lock()
        let fade = planned ?? chosenCrossfade
        crossfadeEnabled = fade.enabled
        crossfadeDurationSeconds = max(0.0, min(12.0, fade.seconds))
        lock.unlock()
    }

    public func setStopAtEndOfCurrentTrack(_ stop: Bool, fadeOutSeconds: Double = 2.0) {
        lock.lock()
        stopAtEndOfCurrentTrack = stop
        endOfTrackFadeOutSeconds = max(0.0, min(15.0, fadeOutSeconds))
        lock.unlock()
    }

    /// Whether the songs overlap in what was read last. The ear is behind by what waits in the ring buffer.
    var isCrossfading: Bool {
        lock.lock()
        defer { lock.unlock() }
        return crossfadeActive
    }

    /// Whether the sleep timer's fade at the end of the song runs in what was read last.
    var isFadingOutAtEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopAtEndOfCurrentTrack && endFadeStartFrame != nil
    }

    public var isLoopActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loopStartFrame != nil && loopEndFrame != nil
    }

    /// Configures a sample-accurate B-exclusive loop window enforced directly inside `readStereoFrames`,
    /// suppressing crossfade and gapless track handoff while armed.
    public func setLoopRange(startSeconds: Double?, endSeconds: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard let aSec = startSeconds, let bSec = endSeconds,
              aSec.isFinite, bSec.isFinite, bSec - aSec >= 0.1 else {
            loopStartFrame = nil
            loopEndFrame = nil
            loopStartSeconds = 0.0
            return
        }
        let sr = max(1.0, primaryDecoder.format.sampleRate)
        let rawStart = min(.max - 1, Int64(clamped: (max(0.0, aSec) * sr).rounded()))
        var rawEnd = max(rawStart + 1, Int64(clamped: (max(0.0, bSec) * sr).rounded()))
        if primaryDecoder.format.totalFrames > 0 {
            rawEnd = min(rawEnd, primaryDecoder.format.totalFrames)
        }
        if rawEnd > rawStart {
            loopStartFrame = rawStart
            loopEndFrame = rawEnd
            loopStartSeconds = Double(rawStart) / sr
            undoCrossfadeLocked()
        } else {
            loopStartFrame = nil
            loopEndFrame = nil
            loopStartSeconds = 0.0
        }
    }

    /// Preloads `track` and its already-opened decoder for zero-gap, Sweet Fade, or Silence-Trimmed transition.
    public func setPreloadedNext(
        track: Track,
        decoder: any PCMStreamDecoder,
        sweetFadePlan: SweetFadePlan? = nil,
        startFrame: Int64 = 0,
        nextAccessRelease: (() -> Void)? = nil
    ) {
        lock.lock()
        hasOutdatedNextSong = crossfadeActive
        if crossfadeActive {
            lock.unlock()
            decoder.close()
            nextAccessRelease?()
            return
        }
        let previousNext = nextDecoder
        let previousRelease = self.nextAccessRelease
        nextTrack = track
        nextDecoder = decoder
        self.nextAccessRelease = nextAccessRelease
        nextTransitionPlan = sweetFadePlan
        nextStartFrame = max(0, startFrame)
        nextResampler = StreamingStereoResampler(
            inputRate: decoder.format.sampleRate,
            outputRate: outputSampleRate
        )
        lock.unlock()

        previousNext?.close()
        previousRelease?()
    }

    public func clearPreloadedNext() {
        lock.lock()
        hasOutdatedNextSong = crossfadeActive
        if crossfadeActive {
            lock.unlock()
            return
        }
        let previousNext = nextDecoder
        let previousRelease = nextAccessRelease
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        nextAccessRelease = nil
        nextTransitionPlan = nil
        nextStartFrame = 0
        lock.unlock()

        previousNext?.close()
        previousRelease?()
    }

    /// - Returns: `false`, with nothing changed, if the decoder has already moved on from `track` to the next song.
    @discardableResult
    public func seekPrimary(toSeconds seconds: Double, in track: Track? = nil) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let track, primaryTrack.id != track.id || primaryTrack.filePath != track.filePath { return false }
        let clamped = max(0.0, seconds)
        try primaryDecoder.seek(toSeconds: clamped)
        loopSeam.reset()
        primaryResampler.reset()
        pendingJoin = nil
        primaryOutputFramesProduced = Int64((clamped * outputSampleRate).rounded())
        endFadeStartFrame = nil
        endFadeGain = 1.0
        undoCrossfadeLocked()
        return true
    }

    /// The song that was already mixed in begins again later. Only where the current one jumps: once the two are heard
    /// together the fade is finished, whatever is switched or queued meanwhile. Broken off, the old song would jump back to
    /// its full level and the new one would lack its beginning.
    private func undoCrossfadeLocked() {
        guard crossfadeActive else { return }
        try? nextDecoder?.seek(toFrame: nextStartFrame)
        nextResampler?.reset()
        crossfadeActive = false
        crossfadeFramesTotal = 0
        crossfadeFramesElapsed = 0
    }

    public func close() {
        lock.lock()
        let p = primaryDecoder
        let n = nextDecoder
        let pRelease = primaryAccessRelease
        let nRelease = nextAccessRelease
        primaryAccessRelease = nil
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        nextAccessRelease = nil
        nextTransitionPlan = nil
        nextStartFrame = 0
        lock.unlock()

        p.close()
        n?.close()
        pRelease?()
        nRelease?()
    }

    /// Reads up to `maxFrames` stereo output frames into `left` and `right`, seamlessly splicing
    /// `nextDecoder` with zero dropped samples on gapless boundaries or equal-power overlap on crossfade.
    public func readStereoFrames(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> (frames: Int, transitions: [MobileGaplessTransition], reachedEOF: Bool) {
        lock.lock()
        defer { lock.unlock() }

        guard maxFrames > 0 else { return (0, [], false) }

        var totalProduced = 0
        var transitions: [MobileGaplessTransition] = []
        var hitFinalEOF = false
        var consecutiveZeroLoopReads = 0
        defer {
            if totalProduced > 0 { loopSeam.played(left: left[totalProduced - 1], right: right[totalProduced - 1]) }
        }

        while totalProduced < maxFrames {
            let remainingInRequest = maxFrames - totalProduced
            let dstL = left.advanced(by: totalProduced)
            let dstR = right.advanced(by: totalProduced)

            if loopStartFrame != nil || crossfadeActive { announceJoin(afterReading: 0, until: totalProduced, in: &transitions) }

            // Sample-accurate B-exclusive practice loop enforcement (suppresses crossfade and preload handoff)
            if let lStart = loopStartFrame, let lEnd = loopEndFrame, lEnd > lStart {
                if primaryResampler.framesHeard(of: primaryDecoder) >= lEnd {
                    try primaryDecoder.seek(toFrame: lStart)
                    primaryResampler.reset()
                    primaryOutputFramesProduced = Int64((loopStartSeconds * outputSampleRate).rounded())
                    loopSeam.wrapped(sampleRate: outputSampleRate)
                    transitions.append(
                        MobileGaplessTransition(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: primaryTrack,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: false,
                            isLoopWrap: true,
                            loopTargetSeconds: loopStartSeconds
                        )
                    )
                }

                let inputRemaining = max(1, lEnd - primaryResampler.framesHeard(of: primaryDecoder))
                let maxFramesBeforeB: Int
                if primaryResampler.isIdentity {
                    maxFramesBeforeB = Int(min(Int64(remainingInRequest), inputRemaining))
                } else {
                    let ratio = outputSampleRate / max(1.0, primaryDecoder.format.sampleRate)
                    maxFramesBeforeB = AudioFrameBoundsMath.clampedResampledOutputFrames(
                        inputRemaining: inputRemaining,
                        ratio: ratio,
                        limit: remainingInRequest
                    )
                }

                let framesRead = try primaryResampler.readStereoFrames(
                    from: primaryDecoder,
                    left: dstL,
                    right: dstR,
                    maxOutputFrames: maxFramesBeforeB
                )
                loopSeam.process(left: dstL, right: dstR, count: framesRead)
                totalProduced += framesRead
                primaryOutputFramesProduced += Int64(framesRead)

                if framesRead == 0 {
                    consecutiveZeroLoopReads += 1
                    if consecutiveZeroLoopReads >= 2 {
                        hitFinalEOF = true
                        break
                    }
                } else {
                    consecutiveZeroLoopReads = 0
                }

                if primaryResampler.framesHeard(of: primaryDecoder) >= lEnd || framesRead < maxFramesBeforeB {
                    try primaryDecoder.seek(toFrame: lStart)
                    primaryResampler.reset()
                    primaryOutputFramesProduced = Int64((loopStartSeconds * outputSampleRate).rounded())
                    loopSeam.wrapped(sampleRate: outputSampleRate)
                    transitions.append(
                        MobileGaplessTransition(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: primaryTrack,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: false,
                            isLoopWrap: true,
                            loopTargetSeconds: loopStartSeconds
                        )
                    )
                }
                continue
            }

            let trimOutFrames: Int64 = {
                guard !stopAtEndOfCurrentTrack,
                      nextDecoder != nil,
                      let plan = nextTransitionPlan,
                      plan.trimOutgoingTrailingSeconds > 0.05,
                      primaryDecoder.format.totalFrames > 0 else { return 0 }
                let raw = Int64(clamped: (plan.trimOutgoingTrailingSeconds * max(1.0, primaryDecoder.format.sampleRate)).rounded())
                return min(raw, max(0, primaryDecoder.format.totalFrames - 1))
            }()
            let effectivePrimaryTotalFrames = max(0, primaryDecoder.format.totalFrames - trimOutFrames)

            // Check whether smart crossfade should engage before primary EOF (or trimmed trailing silence boundary)
            if !stopAtEndOfCurrentTrack,
               !crossfadeActive,
               crossfadeEnabled,
               crossfadeDurationSeconds > 0.05,
               let nTrack = nextTrack,
               nextDecoder != nil,
               nextResampler != nil,
               MobileAudioEngine.shouldCrossfade(
                   from: primaryTrack,
                   to: nTrack,
                   crossfadeEnabled: crossfadeEnabled,
                   crossfadeDurationSeconds: crossfadeDurationSeconds
               ) {
                let primarySR = max(1.0, primaryDecoder.format.sampleRate)
                if effectivePrimaryTotalFrames > 0 {
                    let remainingSourceFrames = max(0, effectivePrimaryTotalFrames - primaryDecoder.currentFrame)
                    let remainingSec = Double(remainingSourceFrames) / primarySR
                    let effectiveXfadeSec = crossfadeSecondsLocked(primaryFrames: effectivePrimaryTotalFrames)
                    if effectiveXfadeSec > 0.05 && remainingSec <= effectiveXfadeSec && remainingSec > 0.01 {
                        crossfadeActive = true
                        crossfadeFramesTotal = max(1, Int64(clamped: (min(effectiveXfadeSec, remainingSec) * outputSampleRate).rounded()))
                        crossfadeFramesElapsed = 0
                        crossfadeNextScale = crossfadeScaleProvider?(
                            primaryTrack, nTrack, (primaryDecoder.format.channels, nextDecoder?.format.channels ?? 2)
                        ) ?? 1.0
                    }
                }
            }

            // Equal-power crossfade overlap path
            if crossfadeActive,
               let nTrack = nextTrack,
               let nDec = nextDecoder,
               let nRes = nextResampler {
                let framesLeftInXfade = max(1, Int(crossfadeFramesTotal - crossfadeFramesElapsed))
                let targetBlendFrames = min(remainingInRequest, framesLeftInXfade)
                ensureCrossfadeScratch(capacity: targetBlendFrames)

                let readP = try scratchPrimaryL.withUnsafeMutableBufferPointer { pL in
                    try scratchPrimaryR.withUnsafeMutableBufferPointer { pR in
                        try primaryResampler.readStereoFrames(
                            from: primaryDecoder,
                            left: pL.baseAddress!,
                            right: pR.baseAddress!,
                            maxOutputFrames: targetBlendFrames
                        )
                    }
                }
                let readN = try scratchNextL.withUnsafeMutableBufferPointer { nL in
                    try scratchNextR.withUnsafeMutableBufferPointer { nR in
                        try nRes.readStereoFrames(
                            from: nDec,
                            left: nL.baseAddress!,
                            right: nR.baseAddress!,
                            maxOutputFrames: targetBlendFrames
                        )
                    }
                }

                let blendCount = max(readP, readN)
                if blendCount > 0 {
                    let invTotal = 1.0 / Double(max(1, crossfadeFramesTotal))
                    let halfPi = Double.pi * 0.5
                    for i in 0..<blendCount {
                        let progress = min(1.0, Double(crossfadeFramesElapsed + Int64(i)) * invTotal)
                        let fadeOut = Float(cos(progress * halfPi))
                        let fadeIn = Float(sin(progress * halfPi)) * crossfadeNextScale
                        let pL = i < readP ? scratchPrimaryL[i] : 0.0
                        let pR = i < readP ? scratchPrimaryR[i] : 0.0
                        let nL = i < readN ? scratchNextL[i] : 0.0
                        let nR = i < readN ? scratchNextR[i] : 0.0
                        // Not limited here: the gain and the limiter come after this.
                        dstL[i] = pL * fadeOut + nL * fadeIn
                        dstR[i] = pR * fadeOut + nR * fadeIn
                    }
                    raiseAfterCancelledFade(left: dstL, right: dstR, frameCount: blendCount)
                    totalProduced += blendCount
                    primaryOutputFramesProduced += Int64(blendCount)
                    crossfadeFramesElapsed += Int64(blendCount)
                }

                // A file can be shorter than it says. Then the next song still finishes its own fade: made the current one
                // now, it would jump to its full level.
                if (readP < targetBlendFrames && readN < targetBlendFrames) || crossfadeFramesElapsed >= crossfadeFramesTotal {
                    let oldDecoder = primaryDecoder
                    let oldRelease = primaryAccessRelease
                    let finished = primaryTrack
                    // The new song has already been heard for the length of the fade.
                    let promotedStartSeconds = Double(nextStartFrame) / max(1.0, nDec.format.sampleRate)
                        + Double(crossfadeFramesElapsed) / max(1.0, outputSampleRate)
                    primaryTrack = nTrack
                    hasOutdatedNextSong = true
                    primaryDecoder = nDec
                    primaryResampler = nRes
                    primaryAccessRelease = nextAccessRelease
                    primaryOutputFramesProduced = outputFrames(of: nextStartFrame, in: nDec) + crossfadeFramesElapsed
                    nextTrack = nil
                    nextDecoder = nil
                    nextResampler = nil
                    nextAccessRelease = nil
                    nextTransitionPlan = nil
                    nextStartFrame = 0
                    loopStartFrame = nil
                    loopEndFrame = nil
                    loopStartSeconds = 0.0
                    crossfadeActive = false
                    crossfadeFramesTotal = 0
                    crossfadeFramesElapsed = 0
                    oldDecoder.close()
                    oldRelease?()

                    transitions.append(
                        MobileGaplessTransition(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: finished,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: true,
                            nextStartSeconds: promotedStartSeconds
                        )
                    )
                }
                continue
            }

            // Standard primary read path (honoring trimmed trailing silence boundary & crossfade window)
            if trimOutFrames > 0,
               !stopAtEndOfCurrentTrack,
               let nTrack = nextTrack,
               let nDec = nextDecoder,
               let nRes = nextResampler,
               primaryDecoder.currentFrame >= effectivePrimaryTotalFrames {
                if primaryFileWentAway { throw SonoKeepError.fileNotFound(primaryTrack.filePath) }
                let oldDecoder = primaryDecoder
                let oldRelease = primaryAccessRelease
                let finished = primaryTrack
                let promotedStartSeconds = Double(nextStartFrame) / max(1.0, nDec.format.sampleRate)
                primaryTrack = nTrack
                hasOutdatedNextSong = true
                primaryDecoder = nDec
                primaryResampler = nRes
                primaryAccessRelease = nextAccessRelease
                primaryOutputFramesProduced = outputFrames(of: nextStartFrame, in: nDec)
                nextTrack = nil
                nextDecoder = nil
                nextResampler = nil
                nextAccessRelease = nil
                nextTransitionPlan = nil
                nextStartFrame = 0
                loopStartFrame = nil
                loopEndFrame = nil
                loopStartSeconds = 0.0
                oldDecoder.close()
                oldRelease?()

                transitions.append(
                    MobileGaplessTransition(
                        frameOffsetInBlock: totalProduced,
                        finishedTrack: finished,
                        nextTrack: primaryTrack,
                        nextFormat: primaryDecoder.format,
                        wasCrossfaded: false,
                        nextStartSeconds: promotedStartSeconds
                    )
                )
                continue
            }

            var chunkRequest = remainingInRequest
            if trimOutFrames > 0, effectivePrimaryTotalFrames > primaryDecoder.currentFrame {
                let inputRemaining = effectivePrimaryTotalFrames - primaryDecoder.currentFrame
                if primaryResampler.isIdentity {
                    chunkRequest = min(chunkRequest, Int(min(Int64(remainingInRequest), inputRemaining)))
                } else {
                    let ratio = outputSampleRate / max(1.0, primaryDecoder.format.sampleRate)
                    chunkRequest = AudioFrameBoundsMath.clampedResampledOutputFrames(
                        inputRemaining: inputRemaining,
                        ratio: ratio,
                        limit: chunkRequest
                    )
                }
            }
            if !stopAtEndOfCurrentTrack,
               crossfadeEnabled,
               crossfadeDurationSeconds > 0.05,
               let nTrack = nextTrack,
               nextDecoder != nil,
               MobileAudioEngine.shouldCrossfade(
                   from: primaryTrack,
                   to: nTrack,
                   crossfadeEnabled: crossfadeEnabled,
                   crossfadeDurationSeconds: crossfadeDurationSeconds
               ) {
                let primarySR = max(1.0, primaryDecoder.format.sampleRate)
                if effectivePrimaryTotalFrames > 0 {
                    let remainingSec = Double(max(0, effectivePrimaryTotalFrames - primaryDecoder.currentFrame)) / primarySR
                    let effectiveXfadeSec = crossfadeSecondsLocked(primaryFrames: effectivePrimaryTotalFrames)
                    let secUntilXfade = remainingSec - effectiveXfadeSec
                    if secUntilXfade.isFinite && secUntilXfade > 0.0 {
                        chunkRequest = AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                            secondsUntilCrossfade: secUntilXfade,
                            outputSampleRate: outputSampleRate,
                            limit: chunkRequest
                        )
                    }
                }
            }

            let readCount = try primaryResampler.readStereoFrames(
                from: primaryDecoder,
                left: dstL,
                right: dstR,
                maxOutputFrames: chunkRequest,
                openNext: !stopAtEndOfCurrentTrack && trimOutFrames == 0 && nextDecoder != nil
                    ? { [unowned self] in openNextForJoin() } : nil
            )

            let hitTrimBoundary = trimOutFrames > 0 && primaryDecoder.currentFrame >= effectivePrimaryTotalFrames
            if readCount > 0 {
                // Apply gentle end-of-song fade out when sleep timer "End of this song" is active
                if stopAtEndOfCurrentTrack && endOfTrackFadeOutSeconds > 0.05 {
                    applyEndOfTrackFadeIfNeeded(
                        left: dstL,
                        right: dstR,
                        frameCount: readCount
                    )
                } else {
                    raiseAfterCancelledFade(left: dstL, right: dstR, frameCount: readCount)
                }
                totalProduced += readCount
                primaryOutputFramesProduced += Int64(readCount)
                announceJoin(afterReading: readCount, until: totalProduced, in: &transitions)
                if !hitTrimBoundary {
                    continue
                }
            }
            announceJoin(afterReading: 0, until: totalProduced, in: &transitions)

            if primaryFileWentAway { throw SonoKeepError.fileNotFound(primaryTrack.filePath) }

            // Primary track reached exact EOF or trimmed trailing silence boundary!
            if !stopAtEndOfCurrentTrack, nextTrack != nil, nextDecoder != nil, nextResampler != nil {
                // TRUE GAPLESS PROMOTION: zero silence frames, immediate continuation!
                let join = promoteNextLocked()
                transitions.append(
                    MobileGaplessTransition(
                        frameOffsetInBlock: totalProduced,
                        finishedTrack: join.finished,
                        nextTrack: primaryTrack,
                        nextFormat: primaryDecoder.format,
                        wasCrossfaded: false,
                        nextStartSeconds: join.startSeconds
                    )
                )
                continue
            }

            hitFinalEOF = true
            break
        }

        return (totalProduced, transitions, hitFinalEOF)
    }

    /// Makes the queued song the current one, after the last frame of the one before.
    private func promoteNextLocked(keepingConverter: Bool = false) -> (finished: Track, startSeconds: Double) {
        guard let nTrack = nextTrack, let nDec = nextDecoder, let nRes = nextResampler else { return (primaryTrack, 0) }
        let oldDecoder = primaryDecoder
        let oldRelease = primaryAccessRelease
        let finished = primaryTrack
        let startSeconds = Double(nextStartFrame) / max(1.0, nDec.format.sampleRate)
        primaryTrack = nTrack
        hasOutdatedNextSong = true
        primaryDecoder = nDec
        if !keepingConverter { primaryResampler = nRes }
        primaryAccessRelease = nextAccessRelease
        primaryOutputFramesProduced = outputFrames(of: nextStartFrame, in: nDec)
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        nextAccessRelease = nil
        nextTransitionPlan = nil
        nextStartFrame = 0
        loopStartFrame = nil
        loopEndFrame = nil
        loopStartSeconds = 0.0
        oldDecoder.close()
        oldRelease?()
        return (finished, startSeconds)
    }

    /// The converter has taken the last frame of the current song and goes on with the queued one. Called inside a read.
    private func openNextForJoin() -> (any PCMStreamDecoder)? {
        guard !primaryFileWentAway, nextTrack != nil, nextResampler != nil, let next = nextDecoder,
              next.format.sampleRate == primaryDecoder.format.sampleRate else { return nil }
        pendingJoin = promoteNextLocked(keepingConverter: true)
        return next
    }

    /// Says where the next song began once its first frame has been returned. A song can also end before the converter
    /// has reached its beginning (`frames` is 0 then). It was played all the same.
    private func announceJoin(afterReading frames: Int, until end: Int, in transitions: inout [MobileGaplessTransition]) {
        guard let join = pendingJoin else { return }
        let framesToGo = primaryResampler.framesUntilNextSong ?? 0
        primaryOutputFramesProduced = Int64((join.startSeconds * outputSampleRate).rounded()) - Int64(framesToGo)
        guard framesToGo <= 0 || frames == 0 else { return }
        transitions.append(
            MobileGaplessTransition(
                frameOffsetInBlock: max(0, end + min(0, framesToGo)),
                finishedTrack: join.finished,
                nextTrack: primaryTrack,
                nextFormat: primaryDecoder.format,
                wasCrossfaded: false,
                nextStartSeconds: join.startSeconds
            )
        )
        pendingJoin = nil
        primaryResampler.forgetNextSong()
    }

    /// How long the two songs overlap: at most 45 % of either, or a short next song would be over before it can be heard.
    private func crossfadeSecondsLocked(primaryFrames: Int64) -> Double {
        var seconds = min(crossfadeDurationSeconds, Double(primaryFrames) / max(1.0, primaryDecoder.format.sampleRate) * 0.45)
        if let next = nextDecoder?.format, next.totalFrames > nextStartFrame {
            seconds = min(seconds, Double(next.totalFrames - nextStartFrame) / max(1.0, next.sampleRate) * 0.45)
        }
        return seconds
    }

    private func ensureCrossfadeScratch(capacity: Int) {
        if scratchPrimaryL.count < capacity {
            scratchPrimaryL = [Float](repeating: 0, count: capacity)
            scratchPrimaryR = [Float](repeating: 0, count: capacity)
            scratchNextL = [Float](repeating: 0, count: capacity)
            scratchNextR = [Float](repeating: 0, count: capacity)
        }
    }

    private func applyEndOfTrackFadeIfNeeded(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        let totalSourceFrames = primaryDecoder.format.totalFrames
        let sourceSR = primaryDecoder.format.sampleRate
        guard totalSourceFrames > 0, sourceSR > 0 else { return }

        let totalOutFrames = Int64(clamped: (Double(totalSourceFrames) / sourceSR * outputSampleRate).rounded())
        let fadeFrames = max(1, Int64((endOfTrackFadeOutSeconds * outputSampleRate).rounded()))
        let fadeStartFrame = max(0, totalOutFrames - fadeFrames)
        let blockStartFrame = primaryOutputFramesProduced
        let blockEndFrame = blockStartFrame + Int64(frameCount)
        guard blockEndFrame > fadeStartFrame else { return }

        // The timer can also be set when the end is already near. The fade is then shorter, but it starts at the full level.
        let begin = endFadeStartFrame ?? max(fadeStartFrame, blockStartFrame)
        endFadeStartFrame = begin
        let invFade = 1.0 / Double(max(1, totalOutFrames - begin))
        for i in 0..<frameCount {
            let pos = blockStartFrame + Int64(i)
            if pos >= begin {
                let remaining = max(0.0, Double(totalOutFrames - pos) * invFade)
                // Smooth cosine fade out to 0.0
                endFadeGain = Float(0.5 - 0.5 * cos(min(1.0, remaining) * Double.pi))
                left[i] *= endFadeGain
                right[i] *= endFadeGain
            }
        }
    }

    /// The sleep timer was switched off while its fade was already being decoded: back up within 50 ms, not at once.
    private func raiseAfterCancelledFade(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        endFadeStartFrame = nil
        guard endFadeGain < 1.0 else { return }
        let step = Float(1.0 / (0.05 * outputSampleRate))
        for i in 0..<frameCount where endFadeGain < 1.0 {
            endFadeGain = min(1.0, endFadeGain + step)
            left[i] *= endFadeGain
            right[i] *= endFadeGain
        }
    }
}

/// A gain that moves to a new value over a few milliseconds instead of jumping there. Belongs to the audio thread alone.
private struct GlidingGain {
    private(set) var value: Float
    private var start: Float
    private var target: Float
    private var framesLeft = 0

    init(_ value: Float) {
        self.value = value
        start = value
        target = value
    }

    /// - Returns: whether the sound was changed. At a gain of 1 not one bit is.
    @inline(__always)
    mutating func apply(
        _ wanted: Float,
        rampFrames: Int,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Bool {
        let wanted = abs(wanted - 1.0) > 1e-6 ? wanted : 1.0
        if wanted != target {
            start = value
            target = wanted
            framesLeft = rampFrames
        }
        guard framesLeft > 0 || value != 1.0 else { return false }
        for i in 0..<frameCount {
            if framesLeft > 0 {
                framesLeft -= 1
                value = framesLeft == 0 ? target : start + (target - start) * roundedFade(1 - Float(framesLeft) / Float(rampFrames))
            }
            left[i] *= value
            right[i] *= value
        }
        return true
    }
}

/// Real-time audio render context shared between the `AVAudioSourceNode` render thread
/// and `MobileAudioEngine`. Zero heap allocations and zero blocking locks on the render thread.
internal final class MobileAudioRenderContext: @unchecked Sendable {
    let ringBuffer: MobileGaplessRingBuffer
    let segmentQueue = MobileLockFreePODQueue<MobileGaplessSegmentMarker>(
        capacityPowerOfTwo: 64,
        defaultValue: .empty
    )
    let eventQueue = MobileLockFreePODQueue<MobileRenderEvent>(
        capacityPowerOfTwo: 128,
        defaultValue: .empty
    )
    let practiceMarkerInQueue = MobileLockFreePODQueue<PracticeLoopMarker>(
        capacityPowerOfTwo: 64,
        defaultValue: .empty
    )
    let practiceMarkerOutQueue = MobileLockFreePODQueue<PracticeLoopMarker>(
        capacityPowerOfTwo: 64,
        defaultValue: .empty
    )
    let probeSlabs: ProbeSlabs
    let privatePCMSource: PrivatePCMSource
    let equalizerDSP: EqualizerDSP
    let nightContourDSP: NightContourDSP
    let replayGainProcessor: ReplayGainProcessor
    let crossfeedDSP: CrossfeedDSP
    let stereoMatrixDSP: StereoMatrixDSP
    let convolutionEngine: ConvolutionEngine
    let clippingDetector: ClippingDetector

    let isPlayingFlag = CompatAtomicBool(false)
    /// The fade of a pause or stop is over, so the audio thread leaves the ring alone until it plays again.
    private let isSilent = CompatAtomicBool(true)
    /// A call or another output stopped the music in the middle of a wave. It comes back with the fade that Play has.
    private let startsAnew = CompatAtomicBool(false)
    let decoderFinishedFlag = CompatAtomicBool(false)
    /// The song could not be read to its end: a drive went away, or the file is damaged.
    let readFailedFlag = CompatAtomicBool(false)
    let activeGeneration = CompatAtomicUInt64(0)
    let renderedRingFrame = CompatAtomicUInt64(0)
    let segmentOriginRingFrame = CompatAtomicUInt64(0)
    let segmentBaseSecondsBits = CompatAtomicUInt64(Double(0.0).bitPattern)
    let outputSampleRateBits = CompatAtomicUInt64(Double(48_000.0).bitPattern)
    let playbackRateBits = CompatAtomicUInt64(Double(1.0).bitPattern)
    let auditionGainLinearBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))
    let fineTrimGainLinearBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))
    let pauseFadeMsBits = CompatAtomicUInt64(Double(12.0).bitPattern)
    let atomicDelayFrames = CompatAtomicUInt64(0)
    let atomicIsCrossfading = CompatAtomicBool(false)

    // Sleep timer fade-out state (written via atomics from MainActor, consumed on RT audio thread)
    let sleepFadeRequested = CompatAtomicBool(false)
    let sleepFadeTotalFrames = CompatAtomicUInt64(0)

    private let crossfade = HeardFade()
    private let endOfSongFade = HeardFade()

    // Audio-thread-exclusive state (never accessed concurrently)
    private var completedEventSentForGeneration: UInt64 = 0
    private var smoothMuteGain: Float = 0.0
    /// While a pause was still fading out, another song or place was put into the ring. It waits there unheard.
    private var isCutDuringPause = false
    private var sleepFadeActiveOnAudioThread: Bool = false
    private var sleepFadeRemainingOnAudioThread: Int64 = 0
    private var sleepFadeTotalOnAudioThread: Int64 = 1
    /// What the sleep fade last turned the sound down to, and from where it started.
    private var sleepFadeGain: Float = 1.0
    private var sleepFadeStartGain: Float = 1.0
    private var auditionGlide: GlidingGain
    private var fineTrimGlide: GlidingGain

    init(
        ringBuffer: MobileGaplessRingBuffer,
        equalizerDSP: EqualizerDSP,
        nightContourDSP: NightContourDSP = NightContourDSP(),
        replayGainProcessor: ReplayGainProcessor,
        crossfeedDSP: CrossfeedDSP,
        stereoMatrixDSP: StereoMatrixDSP,
        convolutionEngine: ConvolutionEngine,
        clippingDetector: ClippingDetector = ClippingDetector(),
        outputSampleRate: Double,
        playbackRate: Double = 1.0,
        auditionLinearGain: Float = 1.0,
        fineTrimLinearGain: Float = 1.0,
        pauseFadeMilliseconds: Double = 12.0,
        probeSlabs: ProbeSlabs = ProbeSlabs(),
        privatePCMSource: PrivatePCMSource = PrivatePCMSource()
    ) {
        self.ringBuffer = ringBuffer
        self.probeSlabs = probeSlabs
        self.privatePCMSource = privatePCMSource
        self.equalizerDSP = equalizerDSP
        self.nightContourDSP = nightContourDSP
        self.replayGainProcessor = replayGainProcessor
        self.crossfeedDSP = crossfeedDSP
        self.stereoMatrixDSP = stereoMatrixDSP
        self.convolutionEngine = convolutionEngine
        self.clippingDetector = clippingDetector
        self.outputSampleRateBits.store(max(8_000.0, outputSampleRate).bitPattern, ordering: .releasing)
        self.playbackRateBits.store(max(0.5, min(2.0, playbackRate)).bitPattern, ordering: .releasing)
        let safeGain: Float = auditionLinearGain.isFinite ? max(0.0, auditionLinearGain) : 1.0
        self.auditionGainLinearBits.store(UInt64(safeGain.bitPattern), ordering: .releasing)
        self.auditionGlide = GlidingGain(safeGain)
        let safeTrim: Float = fineTrimLinearGain.isFinite ? max(0.0, min(1.0, fineTrimLinearGain)) : 1.0
        self.fineTrimGainLinearBits.store(UInt64(safeTrim.bitPattern), ordering: .releasing)
        self.fineTrimGlide = GlidingGain(safeTrim)
        let safeFadeMs = pauseFadeMilliseconds.isFinite ? max(12.0, min(500.0, pauseFadeMilliseconds)) : 12.0
        self.pauseFadeMsBits.store(safeFadeMs.bitPattern, ordering: .releasing)
    }

    var currentAuditionLinearGain: Float {
        let raw = UInt32(truncatingIfNeeded: auditionGainLinearBits.load(ordering: .acquiring))
        let gain = Float(bitPattern: raw)
        return gain.isFinite && gain >= 0.0 ? gain : 1.0
    }

    func setAuditionLinearGain(_ linear: Float) {
        let safeGain: Float = linear.isFinite ? max(0.0, linear) : 1.0
        auditionGainLinearBits.store(UInt64(safeGain.bitPattern), ordering: .releasing)
    }

    var currentFineDigitalTrimLinearGain: Float {
        let raw = UInt32(truncatingIfNeeded: fineTrimGainLinearBits.load(ordering: .acquiring))
        let gain = Float(bitPattern: raw)
        return (gain.isFinite && gain >= 0.0 && gain <= 1.0) ? gain : 1.0
    }

    func setFineDigitalTrimLinearGain(_ linear: Float) {
        let safeTrim: Float = linear.isFinite ? max(0.0, min(1.0, linear)) : 1.0
        fineTrimGainLinearBits.store(UInt64(safeTrim.bitPattern), ordering: .releasing)
    }

    var pauseFadeMilliseconds: Double {
        let bits = pauseFadeMsBits.load(ordering: .acquiring)
        let ms = Double(bitPattern: bits)
        return (ms.isFinite && ms >= 12.0 && ms <= 500.0) ? ms : 12.0
    }

    func setPauseFadeMilliseconds(_ ms: Double) {
        let clamped = ms.isFinite ? max(12.0, min(500.0, ms)) : 12.0
        pauseFadeMsBits.store(clamped.bitPattern, ordering: .releasing)
    }

    var outputSampleRate: Double {
        let bits = outputSampleRateBits.load(ordering: .acquiring)
        let sr = Double(bitPattern: bits)
        return sr > 0 ? sr : 48_000.0
    }

    var playbackRate: Double {
        let bits = playbackRateBits.load(ordering: .acquiring)
        let rate = Double(bitPattern: bits)
        return (rate >= 0.5 && rate <= 2.0) ? rate : 1.0
    }

    func setSegmentTiming(originRingFrame: UInt64, baseSeconds: Double) {
        segmentOriginRingFrame.store(originRingFrame, ordering: .releasing)
        segmentBaseSecondsBits.store(baseSeconds.bitPattern, ordering: .releasing)
    }

    func currentPlaybackSeconds() -> Double {
        let sr = outputSampleRate
        let rate = playbackRate
        let currentFrame = renderedRingFrame.load(ordering: .acquiring)
        let originFrame = segmentOriginRingFrame.load(ordering: .acquiring)
        let baseSec = Double(bitPattern: segmentBaseSecondsBits.load(ordering: .acquiring))
        let deltaFrames = Int64(bitPattern: currentFrame &- originFrame)
        guard deltaFrames > 0 else { return max(0.0, baseSec) }
        return max(0.0, baseSec + (Double(deltaFrames) * rate) / sr)
    }

    func beginSleepFade(durationSeconds: Double) {
        let frames = max(1, Int64(clamped: (max(0.2, durationSeconds) * outputSampleRate).rounded()))
        sleepFadeTotalFrames.store(UInt64(frames), ordering: .releasing)
        sleepFadeRequested.store(true, ordering: .releasing)
    }

    func cancelSleepFade() {
        sleepFadeRequested.store(false, ordering: .releasing)
        sleepFadeTotalFrames.store(0, ordering: .releasing)
    }

    /// The fade of a countdown, or the one at the end of the last song when that is what is heard now.
    var isSleepFading: Bool {
        sleepFadeTotalFrames.load(ordering: .acquiring) != 0
            || endOfSongFade.isAudible(at: renderedRingFrame.load(ordering: .acquiring)) && isPlayingFlag.load(ordering: .acquiring)
    }

    /// Called by the decoder after every block it has read, with the place of that block in the ring.
    func noteCrossfade(isRunning: Bool, blockStart: UInt64, blockFrames: Int) {
        crossfade.note(isRunning: isRunning, blockStart: blockStart, blockFrames: blockFrames, heard: renderedRingFrame.load(ordering: .acquiring))
    }

    /// The same for the sleep timer's fade at the end of a song.
    func noteEndOfSongFade(isRunning: Bool, blockStart: UInt64, blockFrames: Int) {
        endOfSongFade.note(isRunning: isRunning, blockStart: blockStart, blockFrames: blockFrames, heard: renderedRingFrame.load(ordering: .acquiring))
    }

    /// Whether the overlap of two songs is what is heard now.
    var isCrossfadeAudible: Bool {
        crossfade.isAudible(at: renderedRingFrame.load(ordering: .acquiring))
    }

    func resetForNewStream(generation: UInt64, originRingFrame: UInt64, baseSeconds: Double) {
        activeGeneration.store(generation, ordering: .releasing)
        decoderFinishedFlag.store(false, ordering: .releasing)
        readFailedFlag.store(false, ordering: .releasing)
        crossfade.reset()
        endOfSongFade.reset()
        cancelSleepFade()
        setSegmentTiming(originRingFrame: originRingFrame, baseSeconds: baseSeconds)
        renderedRingFrame.store(originRingFrame, ordering: .releasing)
    }

    /// The gain of a song that takes over at `originRingFrame`, after a flush there. It travels through the ring like the
    /// gain of a song that follows by itself: set from outside, it would jump while the song is already heard.
    func setNewStreamGain(_ gain: ReplayGainComputation, preventClipping: Bool, generation: UInt64, originRingFrame: UInt64) {
        _ = segmentQueue.push(MobileGaplessSegmentMarker(
            ringFrame: originRingFrame,
            markerID: 0,
            generation: generation,
            replayGainLinear: gain.isActive ? gain.linearGain : 1.0,
            replayGainBypassed: !gain.isActive,
            preventClipping: preventClipping,
            sampleRate: outputSampleRate,
            isNewStream: true
        ))
    }

    /// Empties the ring for another song or place. As long as something is heard, if only the fade of a pause, the audio
    /// thread has to do that: it alone moves on in the ring, and it lets the wave fade out.
    /// - Parameter isOutputRunning: a call stops the output in the middle of a wave. Then nobody else would empty the ring,
    ///   and every jump during the call would fill it further until the new music no longer fits.
    func flushRing(isOutputRunning: Bool) -> UInt64 {
        let isAtRest = isSilent.load(ordering: .acquiring) && !isPlayingFlag.load(ordering: .acquiring)
        return ringBuffer.flush(consumerIsStopped: !isOutputRunning || isAtRest)
    }

    /// To be called before the output starts, while nothing asks for sound.
    func outputWillStart() { startsAnew.store(true, ordering: .releasing) }

    func setAlgorithmicDelayFrames(_ frames: Int) {
        atomicDelayFrames.store(UInt64(max(0, frames)), ordering: .releasing)
    }

    var practiceMarkerAvailableCapacity: Int {
        practiceMarkerInQueue.availableCapacity
    }

    @discardableResult
    func enqueuePracticeLoopMarker(_ marker: PracticeLoopMarker) -> Bool {
        practiceMarkerInQueue.push(marker)
    }

    /// Real-time audio render method invoked by `AVAudioSourceNode` (and reusable directly in tests).
    /// Returns `true` when isolated private PCM replay produced the buffer (bypassing normal DSP, telemetry, and probe feedback).
    @discardableResult
    func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Bool {
        guard frameCount > 0 else { return false }

        // Isolated private PCM audition/difference/EarMatch replay at final output: bypasses normal ring, DSP, telemetry, and probe feedback.
        if privatePCMSource.isActive {
            let trimGain = currentFineDigitalTrimLinearGain
            if privatePCMSource.render(left: left, right: right, count: frameCount, gain: trimGain) {
                return true
            }
        }

        let playing = isPlayingFlag.load(ordering: .acquiring)
        let gen = activeGeneration.load(ordering: .acquiring)
        let sr = outputSampleRate
        if startsAnew.exchange(false, ordering: .acquiringAndReleasing) { smoothMuteGain = 0 }

        // Handle newly requested sleep fade-out
        if sleepFadeRequested.exchange(false, ordering: .acquiringAndReleasing) {
            let total = Int64(sleepFadeTotalFrames.load(ordering: .acquiring))
            if total > 0 {
                sleepFadeActiveOnAudioThread = true
                sleepFadeStartGain = sleepFadeGain
                sleepFadeTotalOnAudioThread = total
                sleepFadeRemainingOnAudioThread = total
            } else {
                sleepFadeActiveOnAudioThread = false
            }
        }
        if sleepFadeTotalFrames.load(ordering: .relaxed) == 0 && sleepFadeActiveOnAudioThread {
            sleepFadeActiveOnAudioThread = false
        }

        // If paused and mute ramp has reached zero, emit silence without consuming ring buffer frames
        if !playing && smoothMuteGain <= 1e-5 {
            smoothMuteGain = 0.0
            if !sleepFadeActiveOnAudioThread { sleepFadeGain = 1.0 }
            isCutDuringPause = false
            isSilent.store(true, ordering: .releasing)
            left.update(repeating: 0.0, count: frameCount)
            right.update(repeating: 0.0, count: frameCount)
            return false
        }

        isSilent.store(false, ordering: .releasing)
        isCutDuringPause = !playing && (isCutDuringPause || ringBuffer.isFlushPending)

        let probeActive = probeSlabs.enabled
        if probeActive {
            probeSlabs.beginChunk()
        }

        let ringStart = ringBuffer.nextReadFrame
        var chunkReliable = true

        // Drop stale markers and apply exact sample-0 boundaries before capturing probe media origin
        while let peeked = segmentQueue.peek(), peeked.generation != gen {
            _ = segmentQueue.pop()
        }
        while let peeked = segmentQueue.peek(),
              peeked.generation == gen,
              Int64(bitPattern: peeked.ringFrame &- ringStart) <= 0 {
            let marker = segmentQueue.pop()!
            applySegmentMarkerOnAudioThread(marker)
        }
        while let peeked = practiceMarkerInQueue.peek(), peeked.transportGeneration != gen {
            _ = practiceMarkerInQueue.pop()
        }
        while let peeked = practiceMarkerInQueue.peek(),
              peeked.transportGeneration == gen,
              Int64(bitPattern: peeked.emittedFrame &- ringStart) <= 0 {
            let marker = practiceMarkerInQueue.pop()!
            applyPracticeMarkerOnAudioThread(marker)
        }

        let startOrigin = segmentOriginRingFrame.load(ordering: .relaxed)
        let startBase = Double(bitPattern: segmentBaseSecondsBits.load(ordering: .relaxed))
        let probeRate = playbackRate
        let startDelta = Int64(bitPattern: ringStart &- startOrigin)
        let probeMediaStart = startBase + (Double(max(0, startDelta)) * probeRate) / max(1.0, sr)

        var isTailOver = false
        var produced = 0
        while produced < frameCount {
            let chunkMax = frameCount - produced
            let currentRead = ringBuffer.nextReadFrame

            // Drop stale segment and practice markers from older generations
            while let peeked = segmentQueue.peek(), peeked.generation != gen {
                _ = segmentQueue.pop()
            }
            while let peeked = practiceMarkerInQueue.peek(), peeked.transportGeneration != gen {
                _ = practiceMarkerInQueue.pop()
            }

            // Apply any segment or practice marker whose boundary has been reached
            while let peeked = segmentQueue.peek(),
                  peeked.generation == gen,
                  Int64(bitPattern: peeked.ringFrame &- currentRead) <= 0 {
                let marker = segmentQueue.pop()!
                if produced > 0 { chunkReliable = false }
                applySegmentMarkerOnAudioThread(marker)
            }
            while let peeked = practiceMarkerInQueue.peek(),
                  peeked.transportGeneration == gen,
                  Int64(bitPattern: peeked.emittedFrame &- currentRead) <= 0 {
                let marker = practiceMarkerInQueue.pop()!
                if produced > 0 { chunkReliable = false }
                applyPracticeMarkerOnAudioThread(marker)
            }

            // Split read at the next upcoming segment or practice marker so DSP and rates update sample-accurately
            var readLimit = chunkMax
            if let nextMarker = segmentQueue.peek(), nextMarker.generation == gen {
                let framesUntilMarker = Int64(bitPattern: nextMarker.ringFrame &- currentRead)
                if framesUntilMarker > 0 && framesUntilMarker < Int64(readLimit) {
                    readLimit = Int(framesUntilMarker)
                }
            }
            if let nextPractice = practiceMarkerInQueue.peek(), nextPractice.transportGeneration == gen {
                let framesUntilPractice = Int64(bitPattern: nextPractice.emittedFrame &- currentRead)
                if framesUntilPractice > 0 && framesUntilPractice < Int64(readLimit) {
                    readLimit = Int(framesUntilPractice)
                }
            }

            let dstL = left.advanced(by: produced)
            let dstR = right.advanced(by: produced)
            let got = isCutDuringPause
                ? ringBuffer.readTail(left: dstL, right: dstR, frameCount: readLimit)
                : ringBuffer.read(left: dstL, right: dstR, frameCount: readLimit)

            if got > 0 {
                applyDSPChainOnAudioThread(left: dstL, right: dstR, frameCount: got)
                produced += got
                renderedRingFrame.store(ringBuffer.currentReadFrame, ordering: .releasing)
            } else {
                // Zero-fill underrun or stream completion tail
                chunkReliable = false
                let tail = frameCount - produced
                dstL.update(repeating: 0.0, count: tail)
                dstR.update(repeating: 0.0, count: tail)
                // What the equalizer and the room correction still hold fades out by itself. Cut off, it would click.
                applyDSPChainOnAudioThread(left: dstL, right: dstR, frameCount: tail)
                produced = frameCount

                if isCutDuringPause {
                    isTailOver = true
                } else if decoderFinishedFlag.load(ordering: .acquiring) && completedEventSentForGeneration != gen {
                    completedEventSentForGeneration = gen
                    isPlayingFlag.store(false, ordering: .releasing)
                    _ = eventQueue.push(MobileRenderEvent(kind: .streamCompleted, generation: gen))
                }
                break
            }
        }

        // Apply click-free configurable play/pause envelope (12 ms ... 500 ms)
        let targetMute: Float = playing ? 1.0 : 0.0
        if abs(smoothMuteGain - targetMute) > 1e-5 {
            chunkReliable = false
            let fadeSeconds = pauseFadeMilliseconds / 1000.0
            let rampFrames = max(1.0, fadeSeconds * sr)
            let step = Float(1.0 / rampFrames)
            var g = smoothMuteGain
            for i in 0..<frameCount {
                if g < targetMute {
                    g = min(targetMute, g + step)
                } else if g > targetMute {
                    g = max(targetMute, g - step)
                }
                left[i] *= g
                right[i] *= g
            }
            smoothMuteGain = g
        } else {
            smoothMuteGain = targetMute
        }
        if isTailOver { smoothMuteGain = 0.0 }

        // Apply smooth sleep timer fade-out envelope
        if sleepFadeActiveOnAudioThread {
            chunkReliable = false
            let invTotal = 1.0 / Double(max(1, sleepFadeTotalOnAudioThread))
            for i in 0..<frameCount {
                if sleepFadeRemainingOnAudioThread > 0 {
                    let frac = Double(sleepFadeRemainingOnAudioThread) * invTotal
                    sleepFadeGain = sleepFadeStartGain * Float(0.5 - 0.5 * cos(min(1.0, max(0.0, frac)) * Double.pi))
                    left[i] *= sleepFadeGain
                    right[i] *= sleepFadeGain
                    sleepFadeRemainingOnAudioThread -= 1
                } else {
                    left[i] = 0.0
                    right[i] = 0.0
                }
            }
            if sleepFadeRemainingOnAudioThread <= 0 {
                sleepFadeActiveOnAudioThread = false
                sleepFadeTotalFrames.store(0, ordering: .releasing)
                isPlayingFlag.store(false, ordering: .releasing)
                smoothMuteGain = 0.0
                sleepFadeGain = 1.0
                _ = eventQueue.push(MobileRenderEvent(kind: .sleepFadeFinished, generation: gen))
            }
        } else if sleepFadeGain < 1.0 {
            // Called off: back up within 50 ms, not at once.
            chunkReliable = false
            let step = Float(1.0 / (0.05 * sr))
            for i in 0..<frameCount where sleepFadeGain < 1.0 {
                sleepFadeGain = min(1.0, sleepFadeGain + step)
                left[i] *= sleepFadeGain
                right[i] *= sleepFadeGain
            }
        }

        // Wait-free read-only Wave M bench probe at final post-DSP PCM handoff
        if probeActive {
            let reliable = chunkReliable && !atomicIsCrossfading.load(ordering: .relaxed)
            let delayFrames = Int(atomicDelayFrames.load(ordering: .relaxed)) + replayGainProcessor.limiterDelayFrames
            probeSlabs.push(
                left,
                right,
                count: frameCount,
                sampleRate: sr,
                generation: gen,
                mediaStart: probeMediaStart,
                rate: probeRate,
                reliable: reliable,
                isDoP: false,
                delayFrames: delayFrames
            )
        }

        return false
    }

    @inline(__always)
    private func applyPracticeMarkerOnAudioThread(_ marker: PracticeLoopMarker) {
        segmentOriginRingFrame.store(marker.emittedFrame, ordering: .releasing)
        segmentBaseSecondsBits.store(marker.sourceMediaSeconds.bitPattern, ordering: .releasing)
        let clampedRate = (marker.effectiveRate.isFinite && marker.effectiveRate >= 0.5 && marker.effectiveRate <= 2.0)
            ? marker.effectiveRate
            : 1.0
        playbackRateBits.store(clampedRate.bitPattern, ordering: .releasing)
        _ = practiceMarkerOutQueue.push(marker)
        _ = eventQueue.push(
            MobileRenderEvent(
                kind: .practiceWrap,
                generation: marker.transportGeneration,
                markerID: 0
            )
        )
    }

    @inline(__always)
    private func applySegmentMarkerOnAudioThread(_ marker: MobileGaplessSegmentMarker) {
        if !marker.isLoopWrap {
            replayGainProcessor.applyOnAudioThread(
                linearGain: marker.replayGainLinear,
                bypassed: marker.replayGainBypassed,
                preventClipping: marker.preventClipping,
                sampleRate: marker.sampleRate,
                afterCrossfade: marker.wasCrossfaded,
                rampFrames: marker.isNewStream ? max(128, ringBuffer.fadeFrames) : 128
            )
        }
        // Its place and speed were set by `resetForNewStream`, and the app already knows the song.
        if marker.isNewStream { return }
        segmentOriginRingFrame.store(marker.ringFrame, ordering: .releasing)
        segmentBaseSecondsBits.store(marker.trackStartSeconds.bitPattern, ordering: .releasing)
        if marker.effectiveRate.isFinite && marker.effectiveRate >= 0.5 && marker.effectiveRate <= 2.0 {
            playbackRateBits.store(marker.effectiveRate.bitPattern, ordering: .releasing)
        }
        _ = eventQueue.push(
            MobileRenderEvent(
                kind: marker.isLoopWrap ? .practiceWrap : .segmentAdvanced,
                generation: marker.generation,
                markerID: marker.markerID
            )
        )
    }

    @inline(__always)
    func applyDSPChainOnAudioThread(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        replayGainProcessor.processGainStereo(left: left, right: right, frameCount: frameCount)
        let glideFrames = max(1, Int(0.010 * outputSampleRate))
        let auditionGainActive = auditionGlide.apply(
            currentAuditionLinearGain, rampFrames: glideFrames, left: left, right: right, frameCount: frameCount
        )
        equalizerDSP.processStereo(left: left, right: right, frameCount: frameCount)
        nightContourDSP.processStereo(left: left, right: right, frameCount: frameCount)
        convolutionEngine.processStereo(left: left, right: right, frameCount: frameCount)
        stereoMatrixDSP.processStereo(left: left, right: right, frameCount: frameCount)
        // Wait-free pre-crossfeed dry tap (only copies when Difference is armed)
        if probeSlabs.enabled {
            probeSlabs.captureDry(left, right, count: frameCount)
        }
        crossfeedDSP.processStereo(left: left, right: right, frameCount: frameCount)
        clippingDetector.observeStereo(left: left, right: right, frameCount: frameCount)
        // Turning a song down needs no limiter. In a blind test it would then sit in the way of only one of the two songs.
        let dspActive = (auditionGainActive && currentAuditionLinearGain > 1)
            || equalizerDSP.isAudioThreadActive
            || nightContourDSP.isAudioThreadEngaged
            || convolutionEngine.isAudioThreadEngaged
            || stereoMatrixDSP.isAudioThreadEngaged
            || crossfeedDSP.isAudioThreadActive
            // Two loud songs together go above full scale.
            || crossfade.touches(blockEndingAt: ringBuffer.currentReadFrame, frames: frameCount)
        replayGainProcessor.processLimiterStereo(
            left: left,
            right: right,
            frameCount: frameCount,
            dspActive: dspActive
        )
        _ = fineTrimGlide.apply(
            currentFineDigitalTrimLinearGain, rampFrames: glideFrames, left: left, right: right, frameCount: frameCount
        )
    }
}

/// Thread-safe box holding pending gapless/crossfade transition metadata off-MainActor.
private final class MobilePendingTransitionsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UInt64: (track: Track, format: MobileEngineFormatSnapshot)] = [:]
    private var nextID: UInt64 = 1

    func register(track: Track, format: MobileEngineFormatSnapshot) -> UInt64 {
        lock.lock()
        let id = nextID
        nextID &+= 1
        items[id] = (track, format)
        lock.unlock()
        return id
    }

    func consume(markerID: UInt64) -> (track: Track, format: MobileEngineFormatSnapshot)? {
        lock.lock()
        let value = items.removeValue(forKey: markerID)
        lock.unlock()
        return value
    }

    func clear() {
        lock.lock()
        items.removeAll()
        lock.unlock()
    }
}

/// Thread-safe box holding the active `MobileGaplessDecoderStream` so async contexts avoid direct NSLock calls.
private final class MobileActiveStreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: MobileGaplessDecoderStream?

    func current() -> MobileGaplessDecoderStream? {
        lock.lock()
        defer { lock.unlock() }
        return stream
    }

    func swap(_ newStream: MobileGaplessDecoderStream?) -> MobileGaplessDecoderStream? {
        lock.lock()
        let old = stream
        stream = newStream
        lock.unlock()
        return old
    }
}

/// Serial decode-queue-only box carrying the active Wave M `PracticePassProcessor` seamlessly
/// from `play` / `seek` prefill into `startBackgroundDecodeLoop` without losing filter or WSOLA state.
private final class MobileDecodePracticeBox: @unchecked Sendable {
    var processor: PracticePassProcessor?
    var generation: UInt64 = 0
    var revision: UInt64 = 0
    var mediaCursor: Double = 0.0

    func reset() {
        processor = nil
        generation = 0
        revision = 0
        mediaCursor = 0.0
    }
}

/// Native iOS/iPadOS gapless audio engine backed by `AVAudioEngine` + `AVAudioSourceNode`,
/// bounded wait-free PCM ring buffer, shared `AudioDecoderFactory` (`ExtAudioFile` + `CSonoKeepCodecs`),
/// shared `EqualizerDSP` / `ReplayGainProcessor` / `CrossfeedDSP`, and full `AVAudioSession`
/// route change + interruption handling.
@MainActor
public final class MobileAudioEngine: BenchProviding, RehearsalTransport {

    // MARK: - Callbacks to MobilePlaybackController

    public var onPlaybackStateChanged: ((PlaybackStatus) -> Void)?
    public var onProgressUpdated: ((Double, Double) -> Void)?
    /// Progress ticks emitted exclusively during `privateAudition` playback so compare/ABX views
    /// can track elapsed time without touching history, scrobbling, Now Playing, or Live Activities.
    public var onPrivateAuditionProgressUpdated: ((Double, Double) -> Void)?
    public var onGaplessTrackAdvanced: ((Track, MobileEngineFormatSnapshot) -> Void)?
    public var onStreamCompleted: (() -> Void)?
    public var onPrivateAuditionStreamCompleted: (() -> Void)?
    public var onSleepFadeFinished: (() -> Void)?
    /// A crossfade or the sleep timer has begun or stopped changing the sound.
    public var onRunningFadesChanged: (() -> Void)?
    private var shownFades: [Bool] = [false, false]
    public var onRouteChanged: ((AudioOutputRouteKind, String) -> Void)?
    public var onRouteChangedWithReason: ((AudioOutputRouteKind, String, AVAudioSession.RouteChangeReason?) -> Void)?
    public var onHeadphonesUnplugged: (() -> Void)?
    public var onInterruptionStateChanged: ((Bool) -> Void)?
    public var onMediaServicesReset: (() -> Void)?
    public var onClippingMetricsChanged: ((ClippingMetrics) -> Void)?
    /// Invoked on the main actor when an isolated private preview (EarMatch sweep or Bench excerpt) finishes naturally at EOF.
    public var onPrivatePreviewCompleted: (() -> Void)?
    public var onError: ((String) -> Void)?

    /// Optional security-scoped access lease resolver for Linked Folders on physical iOS devices.
    /// Given a file path, returns a release closure to invoke once the file is no longer being accessed.
    public var securityScopedAccessResolver: (@Sendable (String) -> (() -> Void)?)? = nil

    /// Optional locked output sample rate held across Blind ABX auditions so switching between A, B, and X
    /// never renegotiates a USB-C DAC sample rate or reveals track identity via relay clicks/latency.
    public var lockedPrivateAuditionSampleRateHz: Double? = nil

    /// Most recent `AVAudioSession.RouteChangeReason` while dispatching route-change callbacks.
    public private(set) var lastRouteChangeReason: AVAudioSession.RouteChangeReason? = nil

    // MARK: - Shared DSP Instances

    public let equalizerDSP: EqualizerDSP
    public let nightContourDSP: NightContourDSP
    public let replayGainProcessor: ReplayGainProcessor
    public let crossfeedDSP: CrossfeedDSP
    public let stereoMatrixDSP: StereoMatrixDSP
    public let convolutionEngine: ConvolutionEngine
    public let clippingDetector: ClippingDetector
    private nonisolated let decodeSpeedDSP = PlaybackSpeedDSP(sampleRate: 48_000.0)
    private nonisolated let desiredPlaybackRateBits = CompatAtomicUInt64(Double(1.0).bitPattern)
    private nonisolated let desiredPreservePitch = CompatAtomicBool(true)
    private nonisolated let desiredAuditionLinearGainBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))
    private nonisolated let desiredFineTrimLinearGainBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))
    private nonisolated let desiredPauseFadeMsBits = CompatAtomicUInt64(Double(12.0).bitPattern)

    // MARK: - Public State

    public private(set) var status: PlaybackStatus = .stopped {
        didSet {
            if status != oldValue, !isPrivateAuditionActive {
                onPlaybackStateChanged?(status)
            }
        }
    }

    /// True while playing a private edition compare / blind ABX audition isolated from history,
    /// scrobbling, gapless queue advancement, Now Playing, and Live Activity updates.
    public private(set) var isPrivateAuditionActive: Bool = false

    /// Active loudness-matching gain trim in dB applied to the current playback segment (`0.0` = unity).
    public private(set) var auditionGainTrimDb: Double = 0.0

    /// Wait-free linear gain applied on the render thread for audition loudness matching (`1.0` at `0 dB`).
    public var currentAuditionLinearGain: Float {
        let raw = UInt32(truncatingIfNeeded: desiredAuditionLinearGainBits.load(ordering: .acquiring))
        let gain = Float(bitPattern: raw)
        return gain.isFinite && gain >= 0.0 ? gain : 1.0
    }

    /// Updates the wait-free audition gain trim in dB (`0.0` restores exact unity `1.0`).
    public func setAuditionGainTrimDb(_ db: Double) {
        let clamped = (!db.isFinite || abs(db) < 0.005) ? 0.0 : max(-24.0, min(12.0, db))
        let linear: Float = clamped == 0.0 ? 1.0 : Float(pow(10.0, clamped / 20.0))
        auditionGainTrimDb = clamped
        desiredAuditionLinearGainBits.store(UInt64(linear.bitPattern), ordering: .releasing)
        renderContext?.setAuditionLinearGain(linear)
    }

    public private(set) var currentTrack: Track?
    public private(set) var currentFormatSnapshot: MobileEngineFormatSnapshot = MobileEngineFormatSnapshot()
    public private(set) var currentRouteKind: AudioOutputRouteKind = .speaker
    public private(set) var currentRouteName: String = "iPhone Speaker"
    public private(set) var lastStartLatencyMilliseconds: Double = 0
    public private(set) var playbackRate: Double = 1.0
    public private(set) var preservePitch: Bool = true
    public private(set) var practiceDrive: PracticeDrive = .unity
    public private(set) var effectivePracticeRatios: DriveRatios = DriveRatios(
        coupledResampleRatio: 1.0,
        stretchRatio: 1.0,
        effectiveMediaRate: 1.0,
        appliedPitchCents: 0.0,
        isUnity: true
    )
    public private(set) var armedPracticeLoop: TrackPracticeLoop? = nil
    public private(set) var armedTrainingPlan: TrainingPlan? = nil
    public private(set) var practicePassIndex: Int = 0
    /// `true` while the mobile engine owns an armed Wave M practice loop (suspends controller progress-callback loop jumps).
    public var isEngineLoopArmed: Bool { armedPracticeLoop != nil }
    /// Wait-free Wave M linked time/frequency/crossfeed bench probe and private preview engine.
    public let benchProbe: BenchProbeEngine
    /// Wave M Rehearsal practice drive and pass-ramp coordinator.
    public let practiceController = PracticeRampController()

    /// Requests iOS `AVAudioSession.setPreferredSampleRate` to match track sample rate when
    /// connected to a USB-C DAC or wired hi-res output (default: ON).
    public var matchUSBDACSampleRate: Bool = true {
        didSet {
            guard matchUSBDACSampleRate != oldValue else { return }
            reapplyPreferredHardwareSampleRateIfNeeded()
        }
    }

    /// Plexamp-inspired Sweet Fades & Silence Trimmer configuration (OFF by default; always preserves gapless albums).
    public var transitionIntelligenceSettings: TransitionIntelligenceSettings = TransitionIntelligenceSettings()

    /// Wave N: Configurable soft play/pause ramp duration (`12.0...500.0 ms`, default `12.0 ms`).
    public var pauseFadeMilliseconds: Double = 12.0 {
        didSet {
            let clamped = pauseFadeMilliseconds.isFinite ? max(12.0, min(500.0, pauseFadeMilliseconds)) : 12.0
            // Setting a property inside its own observer does not run the observer again, so carry on and apply it.
            if clamped != pauseFadeMilliseconds { pauseFadeMilliseconds = clamped }
            desiredPauseFadeMsBits.store(clamped.bitPattern, ordering: .releasing)
            renderContext?.setPauseFadeMilliseconds(clamped)
        }
    }

    /// Wave N: ISO 226:2023 dynamic equal-loudness compensation settings ("Night Contour").
    public var nightContourSettings: NightContourSettings = NightContourSettings() {
        didSet {
            nightContourDSP.configure(nightContourSettings)
            refreshFormatSnapshotDSPStages()
        }
    }

    /// Wave N: Fine digital output trim (`-24.0...0.0 dB`, default `0.0`) solving iOS 16-step USB-DAC coarse volume steps.
    public var fineDigitalTrimDb: Double = 0.0 {
        didSet {
            let clamped = fineDigitalTrimDb.isFinite ? max(-24.0, min(0.0, fineDigitalTrimDb)) : 0.0
            // Setting a property inside its own observer does not run the observer again, so carry on and apply it.
            if clamped != fineDigitalTrimDb { fineDigitalTrimDb = clamped }
            let linear: Float = abs(clamped) < 0.005 ? 1.0 : Float(pow(10.0, clamped / 20.0))
            desiredFineTrimLinearGainBits.store(UInt64(linear.bitPattern), ordering: .releasing)
            renderContext?.setFineDigitalTrimLinearGain(linear)
            refreshFormatSnapshotDSPStages()
        }
    }

    /// Wait-free linear gain currently applied on the render thread for fine digital trim (`1.0` at `0 dB`).
    public var currentFineDigitalTrimLinearGain: Float {
        let raw = UInt32(truncatingIfNeeded: desiredFineTrimLinearGainBits.load(ordering: .acquiring))
        let gain = Float(bitPattern: raw)
        return (gain.isFinite && gain >= 0.0 && gain <= 1.0) ? gain : 1.0
    }

    /// Wave N: Latching post-DSP headroom clipping counter and recommended attenuation readout.
    public private(set) var clippingMetrics: ClippingMetrics = .zero

    /// Applies Wave N Night Contour settings live to the real-time DSP render path.
    public func applyNightContourSettings(_ settings: NightContourSettings) {
        nightContourSettings = settings
    }

    /// Resets the latching post-DSP headroom clipping counter cleanly.
    public func resetClippingCounter() {
        clippingDetector.reset()
        clippingMetrics = .zero
        onClippingMetricsChanged?(.zero)
    }

    /// Synchronizes `clippingMetrics` immediately from the wait-free audio-thread detector.
    public func refreshClippingMetrics() {
        let latest = clippingDetector.snapshot()
        guard latest != clippingMetrics else { return }
        clippingMetrics = latest
        onClippingMetricsChanged?(latest)
    }

    /// Plays a safety-capped (`<= -24 dBFS`) EarMatch psychoacoustic probe via isolated `PrivatePCMSource` replay.
    public func previewEarMatch(_ config: EarMatchProbeConfig) async throws {
        try await benchProbe.previewEarMatch(config)
    }

    /// Stops any active EarMatch psychoacoustic probe preview cleanly.
    public func stopEarMatchPreview() {
        benchProbe.stopPreview()
    }

    public var audioSessionReportedSampleRateHz: Double {
        if enableAudioSession {
            let sr = AVAudioSession.sharedInstance().sampleRate
            if sr >= 8_000.0 { return sr }
        }
        return configuredOutputSampleRate
    }

    public var configuredSampleRateHz: Double {
        configuredOutputSampleRate
    }

    public var crossfadeEnabled: Bool = false {
        didSet {
            updateDecodeStreamCrossfade()
        }
    }

    public var crossfadeDurationSeconds: Double = 4.0 {
        didSet {
            let clamped = max(0.5, min(12.0, crossfadeDurationSeconds))
            if clamped != crossfadeDurationSeconds { crossfadeDurationSeconds = clamped }
            updateDecodeStreamCrossfade()
        }
    }

    public var replayGainSettings: ReplayGainSettings = ReplayGainSettings(
        mode: .auto,
        preampDb: 0.0,
        nonReplayGainPreampDb: -4.0,
        preventClipping: true
    ) {
        didSet {
            liveRGBox.update(settings: replayGainSettings, isSequentialAlbumPlayback: isSequentialAlbumPlayback)
            reapplyCurrentTrackReplayGain()
        }
    }

    public var isSequentialAlbumPlayback: Bool = true {
        didSet {
            liveRGBox.update(settings: replayGainSettings, isSequentialAlbumPlayback: isSequentialAlbumPlayback)
            reapplyCurrentTrackReplayGain()
        }
    }

    // MARK: - Private Audio Graph & Decode Pipeline

    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var configuredOutputSampleRate: Double = 48_000.0
    public let telemetryTap = AudioTelemetryTap()
    private let probeSlabs = ProbeSlabs()
    private let privatePCMSource = PrivatePCMSource()
    internal var renderContext: MobileAudioRenderContext?
    private nonisolated let livePracticeBox = LivePracticeSessionBox()
    private nonisolated let decodePracticeBox = MobileDecodePracticeBox()
    private var isPrivateOnlyEngineRunning: Bool = false

    private let decodeQueue = DispatchQueue(
        label: "audio.sonokeep.ios.mobileAudioEngine.decode",
        qos: .userInitiated
    )
    private let preloadQueue = DispatchQueue(
        label: "audio.sonokeep.ios.mobileAudioEngine.preload",
        qos: .utility
    )
    private nonisolated let activeStreamBox = MobileActiveStreamBox()
    /// The song being decoded and the one opened after it. Tests wait on these.
    internal nonisolated var decoderStream: MobileGaplessDecoderStream? { activeStreamBox.current() }
    private nonisolated let decodeLoopActive = CompatAtomicBool(false)
    private nonisolated let decodeCancelGeneration = CompatAtomicUInt64(0)
    private nonisolated let preloadGeneration = CompatAtomicUInt64(0)
    private nonisolated let decodeLoopWakeCount = CompatAtomicUInt64(0)
    private nonisolated let decodeWakeCondition = NSCondition()
    private var currentGeneration: UInt64 = 0

    private nonisolated let pendingTransitionsBox = MobilePendingTransitionsBox()

    private nonisolated let liveRGBox = LiveReplayGainSettingsBox()
    private var pollTimer: Timer?
    private var pendingEnginePauseTask: Task<Void, Never>?
    /// Skipping, jumping and stopping fade over this time instead of cutting the wave.
    private static let cutFadeSeconds = 0.010
    public private(set) var isBackgroundPlaybackMode: Bool = false
    /// Count of decode-loop condition wait wakeups (exposed for unit tests proving 0 wakeups while paused).
    public nonisolated var decodeLoopWaitWakeupsForTesting: UInt64 {
        decodeLoopWakeCount.load(ordering: .relaxed)
    }
    /// Whether the underlying `AVAudioEngine` is currently running (exposed for idle-engine regression tests).
    public var isAudioEngineRunningForTesting: Bool {
        audioEngine?.isRunning == true
    }
    private var isSeeking: Bool = false
    /// False once the sleep timer's fade was called off. The audio thread may have reported its end just before.
    private var isSleepFading = false
    /// The `currentGeneration` of a song that is still being opened. `status` can't tell: a pause meanwhile changes it.
    private var openingGeneration: UInt64?
    private var isOpeningSong: Bool { openingGeneration == currentGeneration }
    /// What is being opened, in case the sound system of the device has to be started anew meanwhile.
    private var openingSong: (track: Track, seconds: Double)?
    /// How the song that is being opened begins. The last press of Play or Pause counts, and so do calls and headphones.
    private var opensPaused = false
    /// Where the listener has moved to in the song that is being opened.
    private var seekWhileOpening: Double?
    /// The output changed its sample rate while a song was opened for the rate before.
    private var outputRateWhileOpening: Double?
    /// Goes up with every new song and every stop, so that skipped songs aren't opened at all.
    private nonisolated let wantedSong = CompatAtomicUInt64(0)
    /// Goes up whenever another song, or none, is to follow the playing one. A jump inside the song doesn't change it.
    private nonisolated let wantedNextSong = CompatAtomicUInt64(0)
    /// Request number of the next song currently opening on `preloadQueue`, or `0` when none is opening.
    private nonisolated let preloadTargetRequest = CompatAtomicUInt64(0)
    /// Request number last finished (installed, cleared, or failed) on `preloadQueue`.
    private nonisolated let preloadFinishedRequest = CompatAtomicUInt64(0)
    /// Mirrors `requestedNextSong != nil` for `decodeQueue` priming checks without hopping to `@MainActor`.
    private nonisolated let hasRequestedNextSong = CompatAtomicBool(false)
    private nonisolated var isPreloadInFlight: Bool {
        let target = preloadTargetRequest.load(ordering: .acquiring)
        return target != 0 && preloadFinishedRequest.load(ordering: .acquiring) != target
    }
    /// The song asked for last to follow the one that is heard. A jump back can find another one in the decoder, or none.
    private var requestedNextSong: Track? {
        didSet { hasRequestedNextSong.store(requestedNextSong != nil, ordering: .releasing) }
    }
    private var pendingSeekTargetSeconds: Double = 0.0
    private var currentTrackDuration: Double = 0
    private var stopAtEndOfCurrentTrack: Bool = false
    private var endOfTrackFadeOutSeconds: Double = 2.0

    // AVAudioSession & AVAudioEngine notifications
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?
    private var engineConfigObserver: NSObjectProtocol?
    private var wasPlayingBeforeInterruption: Bool = false
    /// Headphones that went away during a call must not bring the music back on the speaker.
    private var outputLeftDuringInterruption = false
    /// A call, Siri or an alarm has the sound.
    public private(set) var isInterrupted = false
    /// How many of them ended without the wish of iOS that the music goes on. Tells what to do with a song that was not
    /// here yet when one ended.
    public private(set) var interruptionsEndedInSilence = 0
    private var resumeRetry: Task<Void, Never>?
    private var isTryingToResumeAfterInterruption = false
    private var sessionActivationError: Error?
    private let enableAudioSession: Bool

    public init(enableAudioSession: Bool = true) {
        self.enableAudioSession = enableAudioSession
        self.equalizerDSP = EqualizerDSP(sampleRate: 48_000.0)
        self.nightContourDSP = NightContourDSP(sampleRate: 48_000.0)
        self.replayGainProcessor = ReplayGainProcessor(sampleRate: 48_000.0)
        self.crossfeedDSP = CrossfeedDSP(preset: .off, sampleRate: 48_000.0)
        self.stereoMatrixDSP = StereoMatrixDSP()
        self.convolutionEngine = ConvolutionEngine()
        self.clippingDetector = ClippingDetector()
        self.benchProbe = BenchProbeEngine(slabs: probeSlabs, replay: privatePCMSource)
        self.liveRGBox.update(settings: replayGainSettings, isSequentialAlbumPlayback: true)

        self.benchProbe.outputRate = { [weak self] in
            self?.configuredOutputSampleRate
        }
        self.benchProbe.ensurePrivateOutputRunning = { [weak self] rate in
            try self?.ensurePrivateReplayOutputRunning(sampleRate: rate)
        }
        self.benchProbe.onPrivateOutputStopped = { [weak self] in
            self?.cleanupPrivateReplayOutputIfIdle()
        }

        if enableAudioSession {
            configureAudioSessionIfNeeded()
            refreshCurrentRoute(notify: false)
            installSessionObservers()
        }
    }

    deinit {
        if let obs = routeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = resetObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = engineConfigObserver { NotificationCenter.default.removeObserver(obs) }
        pendingEnginePauseTask?.cancel()
        pollTimer?.invalidate()
        let nextCancel = decodeCancelGeneration.load(ordering: .acquiring) &+ 1
        decodeCancelGeneration.store(nextCancel, ordering: .releasing)
        decodeWakeCondition.lock()
        decodeWakeCondition.broadcast()
        decodeWakeCondition.unlock()
        audioEngine?.stop()
        let stream = activeStreamBox.swap(nil)
        stream?.close()
    }

    /// Switches between foreground low-latency / 10 Hz UI polling and background battery-saving mode
    /// (40 ms IO buffer + low-frequency event polling while keeping gapless playback smooth).
    public func setBackgroundPlaybackMode(_ isBackground: Bool) {
        guard isBackgroundPlaybackMode != isBackground else { return }
        isBackgroundPlaybackMode = isBackground
        if enableAudioSession {
            try? AVAudioSession.sharedInstance().setPreferredIOBufferDuration(isBackground ? 0.040 : 0.012)
        }
        if pollTimer != nil {
            stopPollTimer()
            startPollTimer()
        }
    }

    nonisolated func signalDecodeWake() {
        decodeWakeCondition.lock()
        decodeWakeCondition.broadcast()
        decodeWakeCondition.unlock()
    }

    // MARK: - Format Support & Refusal (DSD is converted to PCM; Explicit WMA Refusal)

    /// Evaluates whether a `Track` is supported on iPhone and iPad using `SupportedMobileFormats`.
    /// Explicitly refuses WMA (`.wma`) with a clear one-line reason.
    public nonisolated static func validateFormat(for track: Track) -> MobileFormatSupportDecision {
        let url = URL(fileURLWithPath: track.filePath)
        return validateFormat(at: url, trackFormat: track.format)
    }

    /// The same decision from the stored format and the file name alone. It never reads the file, so the main thread
    /// can't get stuck on a song that iCloud has to fetch first. The decode queue checks the first bytes before decoding.
    public nonisolated static func validateFormatWithoutReading(for track: Track) -> MobileFormatSupportDecision {
        if track.format != .unknown {
            let decision = SupportedMobileFormats.evaluate(format: track.format)
            if !decision.isSupported { return decision }
        }
        let ext = URL(fileURLWithPath: track.filePath).pathExtension
        if !ext.isEmpty {
            let extDecision = SupportedMobileFormats.evaluate(fileExtension: ext)
            if !extDecision.isSupported { return extDecision }
        }
        return track.format != .unknown
            ? SupportedMobileFormats.evaluate(format: track.format)
            : SupportedMobileFormats.evaluate(fileExtension: ext)
    }

    /// Evaluates whether an audio file URL (and optional known `AudioFormat`) is supported on iOS/iPadOS.
    public nonisolated static func validateFormat(
        at url: URL,
        trackFormat: AudioFormat? = nil
    ) -> MobileFormatSupportDecision {
        if let fmt = trackFormat, fmt != .unknown {
            let decision = SupportedMobileFormats.evaluate(format: fmt)
            if !decision.isSupported {
                return decision
            }
        }

        let ext = url.pathExtension
        if !ext.isEmpty {
            let extDecision = SupportedMobileFormats.evaluate(fileExtension: ext)
            if !extDecision.isSupported {
                return extDecision
            }
        }

        if FileManager.default.fileExists(atPath: url.path),
           let magic = MetadataIO.detectMagicFormat(at: url) {
            return SupportedMobileFormats.evaluate(format: magic)
        }

        if let fmt = trackFormat, fmt != .unknown {
            return SupportedMobileFormats.evaluate(format: fmt)
        }
        return SupportedMobileFormats.evaluate(fileExtension: ext)
    }

    // MARK: - Smart Crossfade Decision (Never Crossfades Consecutive Album Tracks)

    /// Determines whether optional crossfade should apply between `current` and `next`.
    ///
    /// Rules:
    /// - Always `false` when `crossfadeEnabled` is `false` (default OFF).
    /// - Always `false` for consecutive gapless tracks from the same album (checks album,
    ///   albumArtist, and sequential track/disc ordering!).
    /// - Always `false` when tracks share the same backing file or CUE sheet.
    public nonisolated static func shouldCrossfade(
        from current: Track,
        to next: Track,
        crossfadeEnabled: Bool,
        crossfadeDurationSeconds: Double
    ) -> Bool {
        guard crossfadeEnabled, crossfadeDurationSeconds > 0.05 else {
            return false
        }
        if current.filePath == next.filePath {
            return false
        }
        if let c1 = current.cueSheetPath, let c2 = next.cueSheetPath, !c1.isEmpty, c1 == c2 {
            return false
        }

        let albumA = AlbumGrouper.stripDiscSuffix(from: current.album).baseTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let albumB = AlbumGrouper.stripDiscSuffix(from: next.album).baseTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !albumA.isEmpty && !albumB.isEmpty {
            let sameAlbumKey = AlbumGrouper.canonicalAlbumKey(for: current) == AlbumGrouper.canonicalAlbumKey(for: next)
            if sameAlbumKey {
                let d1 = current.discNumber ?? AlbumGrouper.stripDiscSuffix(from: current.album).inferredDisc ?? 1
                let d2 = next.discNumber ?? AlbumGrouper.stripDiscSuffix(from: next.album).inferredDisc ?? 1
                guard let t1 = current.trackNumber, let t2 = next.trackNumber else {
                    // Same album without explicit track numbers: preserve gapless flow
                    return false
                }
                // Consecutive track on same disc (e.g. Track 1 -> Track 2)
                if d1 == d2 && t2 == t1 + 1 {
                    return false
                }
                // Sequential disc boundary (e.g. Disc 1 last track -> Disc 2 Track 1)
                if d2 == d1 + 1 && t2 == 1 {
                    return false
                }
            }
        }

        return true
    }

    // MARK: - Output Route Classification

    public nonisolated static func classifyPort(portType: AVAudioSession.Port, portName: String) -> AudioOutputRouteKind {
        let lowerName = portName.lowercased()
        switch portType {
        case .usbAudio:
            return .usbDAC
        case .carAudio:
            return .carPlay
        case .headphones, .lineOut, .headsetMic:
            if lowerName.contains("usb") || lowerName.contains("dac") {
                return .usbDAC
            }
            return .wiredHeadphones
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return lowerName.contains("airpods") ? .airPods : .bluetooth
        case .airPlay:
            return lowerName.contains("airpods") ? .airPods : .airPlay
        case .builtInSpeaker, .builtInReceiver:
            return .speaker
        default:
            if lowerName.contains("usb") || lowerName.contains("dac") { return .usbDAC }
            if lowerName.contains("airpods") { return .airPods }
            if lowerName.contains("airplay") { return .airPlay }
            if lowerName.contains("carplay") { return .carPlay }
            if lowerName.contains("headphone") { return .wiredHeadphones }
            if lowerName.contains("bluetooth") { return .bluetooth }
            return .speaker
        }
    }

    public nonisolated static func classifyRoute(outputs: [AVAudioSessionPortDescription]) -> (kind: AudioOutputRouteKind, name: String) {
        guard let primary = outputs.first else {
            return (.speaker, "iPhone Speaker")
        }
        let kind = classifyPort(portType: primary.portType, portName: primary.portName)
        let displayName = primary.portName.trimmingCharacters(in: .whitespacesAndNewlines)
        return (kind, displayName.isEmpty ? kind.displayName : displayName)
    }

    // MARK: - Playback Control

    /// Opens and begins playback of `track`, priming an immediate initial PCM burst for < 150 ms
    /// tap-to-sound and asynchronously preloading `nextTrack` for zero-gap transitions.
    ///
    /// When `privateAudition` is `true`, playback stays isolated from play history, scrobbling,
    /// queue advancement, Now Playing, and Live Activity callbacks, and applies `auditionGainTrimDb`
    /// directly without ReplayGain tag stacking.
    public func play(
        track: Track,
        nextTrack: Track? = nil,
        startAtSeconds: Double = 0.0,
        startPaused: Bool = false,
        privateAudition: Bool = false,
        auditionGainTrimDb: Double = 0.0,
        preserveInterruptionState: Bool = false
    ) async throws {
        try await playInternal(
            track: track,
            nextTrack: nextTrack,
            startAtSeconds: startAtSeconds,
            startPaused: startPaused,
            privateAudition: privateAudition,
            auditionGainTrimDb: auditionGainTrimDb,
            preserveInterruptionState: preserveInterruptionState
        )
    }

    private func playInternal(
        track: Track,
        nextTrack: Track? = nil,
        startAtSeconds: Double = 0.0,
        startPaused: Bool = false,
        privateAudition: Bool = false,
        auditionGainTrimDb: Double = 0.0,
        preserveInterruptionState: Bool
    ) async throws {
        let tapStart = CFAbsoluteTimeGetCurrent()
        benchProbe.stopListening()
        if !preserveInterruptionState {
            resumeRetry?.cancel()
            resumeRetry = nil
            wasPlayingBeforeInterruption = false
            outputLeftDuringInterruption = false
        }
        resetClippingCounter()
        isPrivateOnlyEngineRunning = false
        isSeeking = false
        if currentTrack?.id != track.id {
            // The practice page is about one song. Its button for the normal speed can't be pressed once another one plays.
            disarmPracticeInternal(resetDrive: true)
        }
        isPrivateAuditionActive = privateAudition
        setAuditionGainTrimDb(auditionGainTrimDb)

        // 1. Validate format synchronously (refuses DSD & WMA immediately with clear one-line reason)
        let validationLease = securityScopedAccessResolver?(track.filePath)
        let decision = Self.validateFormatWithoutReading(for: track)
        let existsOnDisk = FileManager.default.fileExists(atPath: track.filePath)
        validationLease?()

        if case .refused(_, let reason) = decision {
            // The song before must not go on sounding while the player says that it has stopped.
            stop()
            if !privateAudition {
                onError?(reason)
            }
            throw SonoKeepError.unsupportedFormat(reason)
        }

        guard existsOnDisk else {
            let msg = String(localized: "Audio file not found for \(track.displayTitle).")
            stop()
            if !privateAudition {
                onError?(msg)
            }
            throw SonoKeepError.fileNotFound(track.filePath)
        }

        // 2. Ensure audio session is active and match USB-C DAC sample rate when requested.
        // During Blind ABX / private audition, lock a single shared output rate so switching
        // tracks never renegotiates a USB-C DAC relay or leaks track identity.
        let preferredTrackRate = Self.preferredPCMOutputSampleRate(for: track)
        let effectivePreferredRate: Double
        if privateAudition {
            effectivePreferredRate = lockedPrivateAuditionSampleRateHz ?? configuredOutputSampleRate
        } else {
            effectivePreferredRate = preferredTrackRate
        }
        if enableAudioSession {
            refreshCurrentRoute(notify: false)
            if startPaused {
                // Getting a paused song ready (app start, switching queues while paused) must not silence another app.
                // resume() activates the session when Play is pressed.
                configureAudioSessionIfNeeded()
            } else if privateAudition {
                activateAudioSessionIfNeeded(preferredSampleRate: effectivePreferredRate)
            } else {
                let shouldRequestExactRate = matchUSBDACSampleRate && (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones)
                activateAudioSessionIfNeeded(preferredSampleRate: shouldRequestExactRate ? preferredTrackRate : 48_000.0)
            }
            refreshCurrentRoute(notify: false)
        }

        // 3. Cancel previous decode loop and bump generation
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        currentGeneration &+= 1
        let gen = currentGeneration
        decodeCancelGeneration.store(gen, ordering: .releasing)
        self.wantedSong.store(gen, ordering: .releasing)
        changeWantedNextSong()
        clearPreloadInFlight()
        requestedNextSong = privateAudition ? nil : nextTrack
        signalDecodeWake()

        clearPendingTransitions()
        outputRateWhileOpening = nil
        opensPaused = startPaused
        seekWhileOpening = nil
        status = .loading

        let targetOutputRate: Double
        if privateAudition {
            targetOutputRate = resolvedOutputSampleRate(fallbackTrackRate: effectivePreferredRate)
        } else {
            targetOutputRate = resolvedOutputSampleRate(fallbackTrackRate: preferredTrackRate)
        }
        try ensureAudioGraphConfigured(outputSampleRate: targetOutputRate)

        guard let ctx = renderContext else {
            throw SonoKeepError.audioEngineError(String(localized: "Mobile audio render context failed to initialize."))
        }
        openingGeneration = gen
        openingSong = (track, startAtSeconds)
        ctx.setAuditionLinearGain(currentAuditionLinearGain)
        ctx.setFineDigitalTrimLinearGain(currentFineDigitalTrimLinearGain)
        ctx.setPauseFadeMilliseconds(pauseFadeMilliseconds)

        let xfadeEnabled = self.crossfadeEnabled && (self.armedPracticeLoop == nil)
        let xfadeDuration = self.crossfadeDurationSeconds
        let stopAtEnd = self.stopAtEndOfCurrentTrack
        let endFadeSec = self.endOfTrackFadeOutSeconds
        let startOffset = max(0.0, startAtSeconds)
        let armedLoopStart = self.armedPracticeLoop?.startSeconds
        let armedLoopEnd = self.armedPracticeLoop?.endSeconds
        let practiceBox = self.livePracticeBox
        let gainSettings = self.liveRGBox
        let decodePractice = self.decodePracticeBox
        let tiSettings = self.transitionIntelligenceSettings
        let convolution = self.convolutionEngine
        let isOutputRunning = audioEngine?.isRunning == true
        let shouldCheckLeadingSilence = !privateAudition
            && tiSettings.skipSilenceEnabled
            && startAtSeconds < 0.001
            && armedLoopStart == nil
            && (track.cueSheetPath == nil || track.cueSheetPath?.isEmpty == true)
            && (track.durationSeconds <= 0 || track.durationSeconds >= 15.0)

        // 4. Open decoder & prime ~85 ms of PCM on high-priority decode queue (< 150 ms target)
        let accessResolver = self.securityScopedAccessResolver
        let wantedSong = self.wantedSong
        typealias OpenedSong = (stream: MobileGaplessDecoderStream, format: DecodedAudioFormat, primedEOF: Bool, effectiveStartOffset: Double)
        let openedSong: OpenedSong?
        do {
            openedSong = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OpenedSong?, any Error>) in
                decodeQueue.async {
                    // Skipped before its turn came: only the last song of many quick skips is opened.
                    guard wantedSong.load(ordering: .acquiring) == gen else {
                        continuation.resume(returning: nil)
                        return
                    }
                    // The song before is heard until this one is open, and no more of it is read.
                    ctx.ringBuffer.fadeOutAtTheEnd()
                    let primaryAccessLease = accessResolver?(track.filePath)
                    var leaseTransferredToStream = false
                    defer {
                        if !leaseTransferredToStream {
                            primaryAccessLease?()
                        }
                    }
                    do {
                        // Double-check real magic bytes on disk before decoding
                        let url = URL(fileURLWithPath: track.filePath)
                        let diskDecision = Self.validateFormat(at: url, trackFormat: track.format)
                        if case .refused(_, let reason) = diskDecision {
                            throw SonoKeepError.unsupportedFormat(reason)
                        }

                        let decoder = try AudioDecoderFactory.open(
                            track: track, decimationFactor: .fitting(dsdRate: track.sampleRate, outputRate: targetOutputRate)
                        )
                        var effectiveStart = startOffset
                        if shouldCheckLeadingSilence {
                            if let env = try? TransitionIntelligence.analyzeEnvelope(
                                at: url,
                                silenceThresholdDb: tiSettings.silenceThresholdDb
                            ), env.leadingSilenceSeconds > 0.25 {
                                let trim = max(0.0, env.leadingSilenceSeconds - 0.15)
                                if trim > 0.05 && (decoder.format.durationSeconds <= 0 || trim + 2.0 < decoder.format.durationSeconds) {
                                    effectiveStart = trim
                                }
                            }
                        }
                        // Skipped while the file was opened. The sound buffer belongs to the next song already.
                        guard wantedSong.load(ordering: .acquiring) == gen else {
                            decoder.close()
                            continuation.resume(returning: nil)
                            return
                        }
                        if effectiveStart > 0.01 {
                            try? decoder.seek(toSeconds: effectiveStart)
                        }

                        let stream = MobileGaplessDecoderStream(
                            track: track,
                            decoder: decoder,
                            outputSampleRate: targetOutputRate,
                            crossfadeEnabled: xfadeEnabled,
                            crossfadeDurationSeconds: xfadeDuration,
                            primaryAccessRelease: primaryAccessLease
                        )
                        stream.crossfadeScaleProvider = { current, next, channels in
                            let (settings, isSequentialAlbum) = gainSettings.snapshot()
                            return ReplayGainProcessor.crossfadeScale(
                                from: current, to: next, settings: settings, isSequentialAlbumPlayback: isSequentialAlbum, channels: channels
                            )
                        }
                        leaseTransferredToStream = true
                        stream.setStopAtEndOfCurrentTrack(stopAtEnd, fadeOutSeconds: endFadeSec)
                        stream.setLoopRange(startSeconds: armedLoopStart, endSeconds: armedLoopEnd)

                        // Converting a long room response takes a while, and the main thread needs it ready below.
                        convolution.updateSampleRate(targetOutputRate)
                        // A fresh start begins with the correction, not with the plain sound that then jumps back by its delay.
                        convolution.reset()

                        // Skipped or stopped meanwhile: the sound buffer is not this song's any more.
                        guard wantedSong.load(ordering: .acquiring) == gen else {
                            stream.close()
                            continuation.resume(returning: nil)
                            return
                        }

                        // Flush old audio and prime an immediate ~85 ms burst
                        let originFrame = ctx.flushRing(isOutputRunning: isOutputRunning)
                        ctx.resetForNewStream(generation: gen, originRingFrame: originFrame, baseSeconds: effectiveStart)
                        let (rgSettings, isSequentialAlbum) = gainSettings.snapshot()
                        ctx.setNewStreamGain(
                            privateAudition ? .unity : ReplayGainProcessor.compute(
                                track: track, settings: rgSettings, isSequentialAlbumPlayback: isSequentialAlbum,
                                channels: decoder.format.channels
                            ),
                            preventClipping: rgSettings.preventClipping,
                            generation: gen,
                            originRingFrame: originFrame
                        )
                        decodePractice.reset()
                        decodePractice.generation = gen
                        decodePractice.mediaCursor = effectiveStart

                        let practiceSnap = practiceBox.snapshot()
                        let activeRate: Double
                        if !practiceSnap.bypassed && practiceSnap.session.active {
                            let proc = try PracticePassProcessor(
                                session: practiceSnap.session,
                                trackID: track.id,
                                sampleRate: targetOutputRate,
                                generation: gen,
                                start: effectiveStart
                            )
                            decodePractice.processor = proc
                            decodePractice.revision = practiceSnap.revision
                            activeRate = (try? RehearsalMath.ratios(for: practiceSnap.session.current).effectiveMediaRate) ?? 1.0
                            ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                            self.decodeSpeedDSP.reset()
                        } else {
                            activeRate = Double(bitPattern: self.desiredPlaybackRateBits.load(ordering: .acquiring))
                            let activePitch = self.desiredPreservePitch.load(ordering: .acquiring)
                            ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                            self.decodeSpeedDSP.configure(rate: activeRate, preservePitch: activePitch, sampleRate: targetOutputRate)
                            self.decodeSpeedDSP.reset()
                        }

                        // Measured in time: at 192 kHz a fixed count is used up before the decode loop has begun.
                        let firstFrames = max(4096, Int(targetOutputRate * 0.085))
                        let primeFrames = decodePractice.processor == nil
                            ? self.decodeSpeedDSP.inputFrames(forFirst: firstFrames) : firstFrames
                        var pL = [Float](repeating: 0, count: primeFrames)
                        var pR = [Float](repeating: 0, count: primeFrames)
                        let result = try pL.withUnsafeMutableBufferPointer { lPtr in
                            try pR.withUnsafeMutableBufferPointer { rPtr in
                                try stream.readStereoFrames(
                                    left: lPtr.baseAddress!,
                                    right: rPtr.baseAddress!,
                                    maxFrames: primeFrames
                                )
                            }
                        }
                        if let proc = decodePractice.processor {
                            let wraps = result.transitions.filter(\.isLoopWrap).map(\.frameOffsetInBlock)
                            var cursorRate = activeRate
                            try proc.process(
                                left: pL,
                                right: pR,
                                count: result.frames,
                                wraps: wraps,
                                eof: result.reachedEOF
                            ) { pcm, marker in
                                guard !pcm.left.isEmpty else { return }
                                if var m = marker {
                                    m.emittedFrame = ctx.ringBuffer.currentWriteFrame
                                    _ = ctx.enqueuePracticeLoopMarker(m)
                                    decodePractice.mediaCursor = m.sourceMediaSeconds
                                    cursorRate = m.effectiveRate
                                }
                                let written = pcm.left.withUnsafeBufferPointer { lPtr in
                                    pcm.right.withUnsafeBufferPointer { rPtr in
                                        ctx.ringBuffer.write(
                                            left: lPtr.baseAddress!,
                                            right: rPtr.baseAddress!,
                                            frameCount: pcm.left.count
                                        )
                                    }
                                }
                                decodePractice.mediaCursor += (Double(written) * cursorRate) / max(1.0, targetOutputRate)
                            }
                        } else if result.frames > 0 {
                            if self.decodeSpeedDSP.isIdentity {
                                _ = pL.withUnsafeBufferPointer { lPtr in
                                    pR.withUnsafeBufferPointer { rPtr in
                                        ctx.ringBuffer.write(
                                            left: lPtr.baseAddress!,
                                            right: rPtr.baseAddress!,
                                            frameCount: result.frames
                                        )
                                    }
                                }
                            } else {
                                var outL: [Float] = []
                                var outR: [Float] = []
                                let stretched = pL.withUnsafeBufferPointer { lPtr in
                                    pR.withUnsafeBufferPointer { rPtr in
                                        self.decodeSpeedDSP.process(
                                            inputLeft: lPtr.baseAddress!,
                                            inputRight: rPtr.baseAddress!,
                                            inputFrames: result.frames,
                                            outLeft: &outL,
                                            outRight: &outR
                                        )
                                    }
                                }
                                if stretched > 0 {
                                    _ = outL.withUnsafeBufferPointer { lPtr in
                                        outR.withUnsafeBufferPointer { rPtr in
                                            ctx.ringBuffer.write(
                                                left: lPtr.baseAddress!,
                                                right: rPtr.baseAddress!,
                                                frameCount: stretched
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        let waitingForNext = result.reachedEOF
                            && !privateAudition
                            && armedLoopStart == nil
                            && self.hasRequestedNextSong.load(ordering: .acquiring)
                        if result.reachedEOF && !waitingForNext {
                            Self.writeRest(of: self.decodeSpeedDSP, to: ctx.ringBuffer)
                            ctx.decoderFinishedFlag.store(true, ordering: .releasing)
                        }

                        continuation.resume(returning: (
                            stream: stream, format: decoder.format, primedEOF: result.reachedEOF && !waitingForNext, effectiveStartOffset: effectiveStart
                        ))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            if gen == currentGeneration {
                stop()
                if !privateAudition {
                    onError?(error.localizedDescription)
                }
            }
            throw error
        }

        // Guard against superseding play() call while opening
        guard let opened = openedSong else { return }
        guard gen == currentGeneration else {
            opened.stream.close()
            return
        }

        if armedLoopStart != nil, armedPracticeLoop == nil {
            // The loop was switched off while the song was opened with it.
            opened.stream.setLoopRange(startSeconds: nil, endSeconds: nil)
        }

        // Swap active stream
        let oldStream = activeStreamBox.swap(opened.stream)
        if let oldStream {
            decodeQueue.async { oldStream.close() }
        }

        // Configure ReplayGain & DSP for this track (bypass ReplayGain tags during private audition
        // so explicit auditionGainTrimDb controls level matching without double-attenuation)
        currentTrack = track
        currentTrackDuration = opened.format.durationSeconds > 0 ? opened.format.durationSeconds : track.effectiveDurationSeconds
        let rg: ReplayGainComputation = privateAudition
            ? .unity
            : ReplayGainProcessor.compute(
                track: track,
                settings: replayGainSettings,
                isSequentialAlbumPlayback: isSequentialAlbumPlayback,
                channels: opened.format.channels
            )
        replayGainProcessor.configure(
            computation: rg,
            preventClipping: replayGainSettings.preventClipping,
            sampleRate: targetOutputRate,
            // While something is heard, only the audio thread may change the gain. `setNewStreamGain` has told it.
            immediate: audioEngine?.isRunning != true
        )
        equalizerDSP.sampleRate = targetOutputRate
        nightContourDSP.setSampleRate(targetOutputRate)
        nightContourDSP.configure(nightContourSettings)
        crossfeedDSP.sampleRate = targetOutputRate
        convolutionEngine.updateSampleRate(targetOutputRate)
        ctx.setAlgorithmicDelayFrames(Int(clamped: (convolutionEngine.latencyMilliseconds * targetOutputRate / 1000.0).rounded()))
        benchProbe.reset(track: track.id, generation: gen)

        let isDSD = (track.format == .dsf || track.format == .dff)
        let dsdLabel = isDSD ? Self.dsdRateLabel(for: track) : nil
        currentFormatSnapshot = MobileEngineFormatSnapshot(
            codecName: opened.format.codecName.isEmpty ? track.format.displayName : opened.format.codecName,
            bitDepth: Self.sourceBitDepth(of: track, decoded: opened.format.bitDepth),
            sampleRateHz: isDSD ? (track.sampleRate > 0 ? track.sampleRate : 2_822_400) : Int(clamped: opened.format.sampleRate.rounded()),
            decodedSampleRateHz: opened.format.sampleRate,
            isFloatingPoint: opened.format.isFloatingPoint,
            channels: opened.format.channels,
            outputSampleRateHz: targetOutputRate,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: rg.isActive ? rg.appliedGainDb : nil,
            isDSDSource: isDSD,
            dsdRateLabel: dsdLabel
        )
        // The labels are read from the snapshot (ReplayGain, channels), so they come after it.
        refreshFormatSnapshotDSPStages()

        // Start audio engine immediately so tap-to-sound stays < 150 ms
        openingGeneration = nil
        if opensPaused {
            ctx.isPlayingFlag.store(false, ordering: .releasing)
            status = .paused
            // The song before may still have been fading out.
            if audioEngine?.isRunning == true { pauseEngineAfterFade(milliseconds: pauseFadeMilliseconds) }
        } else {
            if startPaused, enableAudioSession {
                // Play was pressed while a song was made ready without asking for the sound output.
                activateAudioSessionIfNeeded(preferredSampleRate: targetOutputRate)
            }
            ctx.isPlayingFlag.store(true, ordering: .releasing)
            if startAudioEngineIfNeeded() {
                // iOS does not promise to say when an interruption is over.
                isInterrupted = false
                status = .playing
                startPollTimer()
            } else {
                ctx.isPlayingFlag.store(false, ordering: .releasing)
                status = .paused
                stopPollTimer()
            }
        }

        lastStartLatencyMilliseconds = (CFAbsoluteTimeGetCurrent() - tapStart) * 1000.0
        let soughtSeconds = seekWhileOpening
        seekWhileOpening = nil
        if isPrivateAuditionActive {
            onPrivateAuditionProgressUpdated?(soughtSeconds ?? opened.effectiveStartOffset, currentTrackDuration)
        } else {
            onProgressUpdated?(soughtSeconds ?? opened.effectiveStartOffset, currentTrackDuration)
        }

        // Preload next track AFTER first audio frames are already live (skipped during private audition or armed practice loop).
        // Start this before the background decode loop so a short track or start near EOF sees the preload in flight.
        // The queue may have changed while the song was opened.
        if !privateAudition, armedPracticeLoop == nil, let next = songToFollow {
            preloadNextTrack(next)
        }

        // Continue filling bounded ring buffer on background decode queue
        if !opened.primedEOF || isPreloadInFlight {
            // The whole rest may be read already, and the song to follow was only named after that.
            ctx.decoderFinishedFlag.store(false, ordering: .releasing)
            startBackgroundDecodeLoop(generation: gen, stream: opened.stream, context: ctx)
        }
        if let soughtSeconds { seek(to: soughtSeconds) }
        if let changedRate = outputRateWhileOpening {
            outputRateWhileOpening = nil
            // It may have changed back since.
            let rate = enableAudioSession ? AVAudioSession.sharedInstance().sampleRate : changedRate
            if !isPrivateAuditionActive, rate >= 8_000.0, abs(rate - configuredOutputSampleRate) >= 1.0 {
                reconfigureForHardwareSampleRateChange(newSampleRate: rate)
            }
        }
    }

    public func pause() {
        resumeRetry?.cancel()
        // Pressing Pause during a call means that the music stays silent after it.
        wasPlayingBeforeInterruption = false
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        isSleepFading = false
        opensPaused = true
        guard let ctx = renderContext else {
            // Without a song there is nothing to go on with, and Play has to start one instead.
            if currentTrack != nil { status = .paused }
            return
        }
        ctx.isPlayingFlag.store(false, ordering: .releasing)
        collectSongChange(from: ctx)
        if currentTrack != nil {
            status = .paused
        }
        if privatePCMSource.isActive {
            isPrivateOnlyEngineRunning = true
            startPollTimer()
        } else {
            stopPollTimer()
        }
        pauseEngineAfterFade(milliseconds: pauseFadeMilliseconds)
    }

    /// Lets a fade reach the speaker, then pauses AVAudioEngine so the audio thread stops waking 100x/sec while paused.
    /// With a locked screen iOS asks for about 85 ms at a time and plays them after the ones before.
    private func pauseEngineAfterFade(milliseconds: Double) {
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clamped: ((milliseconds + 190.0) * 1_000_000.0).rounded()))
            guard !Task.isCancelled, let self, self.status != .playing else { return }
            if self.privatePCMSource.isActive {
                self.isPrivateOnlyEngineRunning = true
                self.startPollTimer()
                self.signalDecodeWake()
                return
            }
            self.audioEngine?.pause()
            self.signalDecodeWake()
        }
    }

    public func resume() {
        if isOpeningSong {
            // It starts by itself as soon as it is open. Until then the song before it must not sound again.
            opensPaused = false
            status = .loading
            return
        }
        guard let ctx = renderContext, currentTrack != nil else { return }
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        if isSeeking {
            // Honor latest playback intent without unmuting pre-seek ring frames; seek completion will arm output.
            resumeRetry?.cancel()
            resumeRetry = nil
            wasPlayingBeforeInterruption = false
            outputLeftDuringInterruption = false
            isInterrupted = false
            status = .playing
            return
        }
        if enableAudioSession {
            // A song that was opened paused has not asked a USB DAC for its own rate yet.
            let wantsExactRate = matchUSBDACSampleRate && !isPrivateAuditionActive
                && (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones)
            let exactRate = wantsExactRate ? currentTrack.map { Self.preferredPCMOutputSampleRate(for: $0) } : nil
            activateAudioSessionIfNeeded(preferredSampleRate: exactRate ?? configuredOutputSampleRate)
        }
        isSleepFading = false
        ctx.cancelSleepFade()
        ctx.isPlayingFlag.store(true, ordering: .releasing)
        if startAudioEngineIfNeeded() {
            // iOS does not promise to say when an interruption is over.
            resumeRetry?.cancel()
            resumeRetry = nil
            wasPlayingBeforeInterruption = false
            outputLeftDuringInterruption = false
            isInterrupted = false
            opensPaused = false
            status = .playing
            startPollTimer()
            signalDecodeWake()
        } else {
            ctx.isPlayingFlag.store(false, ordering: .releasing)
            status = .paused
            stopPollTimer()
        }
    }

    public func stop() {
        resumeRetry?.cancel()
        resumeRetry = nil
        wasPlayingBeforeInterruption = false
        outputLeftDuringInterruption = false
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        isPrivateOnlyEngineRunning = false
        isSeeking = false
        currentGeneration &+= 1
        decodeCancelGeneration.store(currentGeneration, ordering: .releasing)
        wantedSong.store(currentGeneration, ordering: .releasing)
        changeWantedNextSong()
        clearPreloadInFlight()
        openingGeneration = nil
        seekWhileOpening = nil
        signalDecodeWake()
        stopPollTimer()
        benchProbe.reset(track: nil, generation: currentGeneration)
        disarmPracticeInternal(resetDrive: false)

        renderContext?.isPlayingFlag.store(false, ordering: .releasing)
        renderContext?.cancelSleepFade()
        _ = renderContext?.ringBuffer.requestFlush()
        if audioEngine?.isRunning == true {
            pauseEngineAfterFade(milliseconds: Self.cutFadeSeconds * 1000.0)
        }

        let oldStream = activeStreamBox.swap(nil)
        if let oldStream {
            decodeQueue.async { oldStream.close() }
        }

        clearPendingTransitions()
        currentTrack = nil
        currentTrackDuration = 0
        stopAtEndOfCurrentTrack = false
        status = .stopped
        isPrivateAuditionActive = false
        setAuditionGainTrimDb(0.0)
        resetClippingCounter()
    }

    public func seek(to seconds: Double) {
        telemetryTap.requestFlush()
        if isOpeningSong {
            // `currentTrack` is still the song before. The wanted one goes to this place once it is open.
            seekWhileOpening = max(0.0, seconds)
            return
        }
        guard let ctx = renderContext, let track = currentTrack else { return }
        let target = max(0.0, min(currentTrackDuration > 0 ? currentTrackDuration : seconds, seconds))
        // Bump generation so any active decode loop exits immediately before seeking
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        currentGeneration &+= 1
        let gen = currentGeneration
        benchProbe.reset(track: track.id, generation: gen)

        guard let stream = activeStreamBox.current() else { return }

        // The decoder reads 2 to 3 s ahead of the speaker. Near the end of a song it has already moved on to the next one,
        // and seeking it would land in that song. Open the song that is heard again instead, as the Mac engine does.
        let decoding = stream.currentTrack
        if decoding.id != track.id || decoding.filePath != track.filePath {
            reopen(track, at: target, followedBy: songToFollow, generation: gen)
            return
        }

        isSeeking = true
        pendingSeekTargetSeconds = target
        decodeCancelGeneration.store(gen, ordering: .releasing)
        signalDecodeWake()
        ctx.isPlayingFlag.store(false, ordering: .releasing)
        clearPendingTransitions()

        let isOutputRunning = audioEngine?.isRunning == true
        let practiceBox = self.livePracticeBox
        let decodePractice = self.decodePracticeBox
        let gains = self.liveRGBox
        let pendingTransitions = self.pendingTransitionsBox

        decodeQueue.async { [weak self] in
            guard let self, self.decodeCancelGeneration.load(ordering: .acquiring) == gen else { return }
            do {
                guard try stream.seekPrimary(toSeconds: target, in: track) else {
                    // The decoder has gone on to the next song since the check above.
                    Task { @MainActor in
                        guard gen == self.currentGeneration else { return }
                        self.isSeeking = false
                        self.reopen(track, at: target, followedBy: self.songToFollow, generation: gen)
                    }
                    return
                }
                // Another jump, another song or Stop came meanwhile.
                guard self.decodeCancelGeneration.load(ordering: .acquiring) == gen else { return }
                let origin = ctx.flushRing(isOutputRunning: isOutputRunning)
                ctx.resetForNewStream(generation: gen, originRingFrame: origin, baseSeconds: target)
                decodePractice.reset()
                decodePractice.generation = gen
                decodePractice.mediaCursor = target

                let outSR = ctx.outputSampleRate
                let practiceSnap = practiceBox.snapshot()
                let activeRate: Double
                if !practiceSnap.bypassed && practiceSnap.session.active {
                    let proc = try PracticePassProcessor(
                        session: practiceSnap.session,
                        trackID: track.id,
                        sampleRate: outSR,
                        generation: gen,
                        start: target
                    )
                    decodePractice.processor = proc
                    decodePractice.revision = practiceSnap.revision
                    activeRate = (try? RehearsalMath.ratios(for: practiceSnap.session.current).effectiveMediaRate) ?? 1.0
                    ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                    self.decodeSpeedDSP.reset()
                } else {
                    activeRate = Double(bitPattern: self.desiredPlaybackRateBits.load(ordering: .acquiring))
                    let activePitch = self.desiredPreservePitch.load(ordering: .acquiring)
                    ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                    self.decodeSpeedDSP.configure(rate: activeRate, preservePitch: activePitch, sampleRate: outSR)
                    self.decodeSpeedDSP.reset()
                }

                // Prime immediate post-seek chunk. At another speed the first music would otherwise all stay in the
                // time-scaler, and the device would find nothing to play.
                let firstFrames = max(2048, Int(outSR * 0.043))
                let primeFrames = decodePractice.processor == nil ? self.decodeSpeedDSP.inputFrames(forFirst: firstFrames) : firstFrames
                var pL = [Float](repeating: 0, count: primeFrames)
                var pR = [Float](repeating: 0, count: primeFrames)
                let res = try pL.withUnsafeMutableBufferPointer { lPtr in
                    try pR.withUnsafeMutableBufferPointer { rPtr in
                        try stream.readStereoFrames(
                            left: lPtr.baseAddress!,
                            right: rPtr.baseAddress!,
                            maxFrames: primeFrames
                        )
                    }
                }
                if let proc = decodePractice.processor {
                    let wraps = res.transitions.filter(\.isLoopWrap).map(\.frameOffsetInBlock)
                    var cursorRate = activeRate
                    try proc.process(
                        left: pL,
                        right: pR,
                        count: res.frames,
                        wraps: wraps,
                        eof: res.reachedEOF
                    ) { pcm, marker in
                        guard !pcm.left.isEmpty else { return }
                        if var m = marker {
                            m.emittedFrame = ctx.ringBuffer.currentWriteFrame
                            _ = ctx.enqueuePracticeLoopMarker(m)
                            decodePractice.mediaCursor = m.sourceMediaSeconds
                            cursorRate = m.effectiveRate
                        }
                        let written = pcm.left.withUnsafeBufferPointer { lPtr in
                            pcm.right.withUnsafeBufferPointer { rPtr in
                                ctx.ringBuffer.write(
                                    left: lPtr.baseAddress!,
                                    right: rPtr.baseAddress!,
                                    frameCount: pcm.left.count
                                )
                            }
                        }
                        decodePractice.mediaCursor += (Double(written) * cursorRate) / max(1.0, outSR)
                    }
                } else if res.frames > 0 {
                    // After a jump to the last moment of a song this first piece already holds the beginning of the next one.
                    Self.announce(
                        res.transitions, writtenFrom: origin, generation: gen,
                        context: ctx, gains: gains, pending: pendingTransitions, speed: self.decodeSpeedDSP
                    )
                    if self.decodeSpeedDSP.isIdentity {
                        _ = pL.withUnsafeBufferPointer { lPtr in
                            pR.withUnsafeBufferPointer { rPtr in
                                ctx.ringBuffer.write(
                                    left: lPtr.baseAddress!,
                                    right: rPtr.baseAddress!,
                                    frameCount: res.frames
                                )
                            }
                        }
                    } else {
                        var outL: [Float] = []
                        var outR: [Float] = []
                        let stretched = pL.withUnsafeBufferPointer { lPtr in
                            pR.withUnsafeBufferPointer { rPtr in
                                self.decodeSpeedDSP.process(
                                    inputLeft: lPtr.baseAddress!,
                                    inputRight: rPtr.baseAddress!,
                                    inputFrames: res.frames,
                                    outLeft: &outL,
                                    outRight: &outR
                                )
                            }
                        }
                        if stretched > 0 {
                            _ = outL.withUnsafeBufferPointer { lPtr in
                                outR.withUnsafeBufferPointer { rPtr in
                                    ctx.ringBuffer.write(
                                        left: lPtr.baseAddress!,
                                        right: rPtr.baseAddress!,
                                        frameCount: stretched
                                    )
                                }
                            }
                        }
                    }
                }
                let waitingForNext = res.reachedEOF
                    && self.hasRequestedNextSong.load(ordering: .acquiring)
                    && (self.isPreloadInFlight || stream.isNextSongOutdated || stream.preloadedNextTrack != nil)
                if res.reachedEOF && !waitingForNext {
                    Self.writeRest(of: self.decodeSpeedDSP, to: ctx.ringBuffer)
                    ctx.decoderFinishedFlag.store(true, ordering: .releasing)
                }

                Task { @MainActor in
                    guard gen == self.currentGeneration else { return }
                    self.isSeeking = false
                    // Honor the latest playback intent (e.g. if pause() or headphone unplug fired mid-seek, stay paused).
                    if self.status == .playing {
                        ctx.isPlayingFlag.store(true, ordering: .releasing)
                        if self.startAudioEngineIfNeeded() {
                            self.isInterrupted = false
                            self.status = .playing
                            self.startPollTimer()
                        } else {
                            ctx.isPlayingFlag.store(false, ordering: .releasing)
                            self.status = .paused
                            self.stopPollTimer()
                        }
                    } else {
                        ctx.isPlayingFlag.store(false, ordering: .releasing)
                        self.stopPollTimer()
                        // The jump called off the sleep that a pause just before it had planned.
                        if self.audioEngine?.isRunning == true {
                            self.pauseEngineAfterFade(milliseconds: self.pauseFadeMilliseconds)
                        }
                    }
                    if self.isPrivateAuditionActive {
                        self.onPrivateAuditionProgressUpdated?(target, self.currentTrackDuration)
                    } else {
                        self.onProgressUpdated?(target, self.currentTrackDuration)
                    }
                    // Changes of the queue wait while two songs are mixed, and a repeat that was read ahead is gone now.
                    if stream.isNextSongOutdated, stream.currentTrack.id == track.id { self.preloadNextTrack(self.songToFollow) }
                    if !res.reachedEOF || waitingForNext || self.isPreloadInFlight {
                        ctx.decoderFinishedFlag.store(false, ordering: .releasing)
                        self.startBackgroundDecodeLoop(generation: gen, stream: stream, context: ctx)
                    }
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    if gen == self.currentGeneration {
                        self.isSeeking = false
                        // Nothing more is decoded. What is left in the buffer is heard, then the song breaks off.
                        ctx.readFailedFlag.store(true, ordering: .releasing)
                        ctx.decoderFinishedFlag.store(true, ordering: .releasing)
                        if self.status == .playing {
                            ctx.isPlayingFlag.store(true, ordering: .releasing)
                            if self.startAudioEngineIfNeeded() {
                                self.isInterrupted = false
                                self.startPollTimer()
                            } else {
                                ctx.isPlayingFlag.store(false, ordering: .releasing)
                                self.status = .paused
                                self.stopPollTimer()
                            }
                        }
                        self.onError?(message)
                    }
                }
            }
        }
    }

    /// After a change of speed, pitch or practice loop. A song that is being opened takes the new values from the start.
    private func decodeAgainFromHere() { decodeAgain(from: currentPlaybackTimeSeconds) }

    /// - Parameter place: read before the speed changed, because it is counted at one speed from the start or the last jump.
    private func decodeAgain(from place: Double) {
        guard !isOpeningSong else { return }
        seek(to: place)
    }

    /// Files that changed their place, by the old path. A song that is decoded already still carries its old one.
    private var movedFiles: [String: String] = [:]

    /// The playing song or the one after it is in another folder now. After a change of the output it is opened again,
    /// and then it has to be found there.
    public func songFileDidMove(from oldPath: String, to newPath: String) {
        movedFiles[newPath] = nil
        movedFiles[oldPath] = newPath
        activeStreamBox.current()?.songFileDidMove(from: oldPath, to: newPath)
        if currentTrack?.filePath == oldPath { currentTrack?.filePath = newPath }
    }

    private func withPlaceNow(_ track: Track) -> Track {
        guard let path = movedFiles[track.filePath] else { return track }
        var moved = track
        moved.filePath = path
        return moved
    }

    /// What follows the song that is heard. Near its end the decoder is already in the next one.
    private var songToFollow: Track? { requestedNextSong.map { withPlaceNow($0) } }

    private func reopen(_ track: Track, at seconds: Double, followedBy _: Track?, generation: UInt64) {
        let wasPrivate = isPrivateAuditionActive
        let trimDb = auditionGainTrimDb
        Task { @MainActor [weak self] in
            guard let self, self.currentGeneration == generation, self.status != .stopped else { return }
            let resumePlaying = (self.status == .playing) && !self.isInterrupted
            let latestNext = wasPrivate ? nil : self.songToFollow
            try? await self.playInternal(
                track: self.withPlaceNow(track),
                nextTrack: latestNext,
                startAtSeconds: seconds,
                startPaused: !resumePlaying,
                privateAudition: wasPrivate,
                auditionGainTrimDb: trimDb,
                preserveInterruptionState: true
            )
        }
    }

    @discardableResult
    private func changeWantedNextSong() -> UInt64 {
        let next = wantedNextSong.load(ordering: .relaxed) &+ 1
        wantedNextSong.store(next, ordering: .releasing)
        return next
    }

    private func clearPreloadInFlight() {
        preloadTargetRequest.store(0, ordering: .releasing)
        signalDecodeWake()
    }

    /// Pre-opens `track` on the dedicated background preload queue so the active stream
    /// transitions gaplessly without ever contending with the active PCM decode loop.
    public func preloadNextTrack(_ track: Track?) {
        preloadNextTrack(track, triesAgain: true)
    }

    /// - Parameter triesAgain: a song that could not be opened is asked for once more. Its file may have been away
    ///   only for that moment, and nobody else would ask for it before the playing song is over.
    private func preloadNextTrack(_ track: Track?, triesAgain: Bool) {
        requestedNextSong = track
        if isOpeningSong {
            // Do not open on the dying stream; `playInternal` preloads `songToFollow` onto the new stream once open.
            changeWantedNextSong()
            clearPreloadInFlight()
            return
        }
        guard let stream = activeStreamBox.current() else {
            clearPreloadInFlight()
            return
        }
        let request = changeWantedNextSong()
        let wantedNextSong = self.wantedNextSong

        if isPrivateAuditionActive || armedPracticeLoop != nil {
            clearPreloadInFlight()
            preloadQueue.async {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
            }
            return
        }

        guard let track else {
            clearPreloadInFlight()
            preloadQueue.async {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
            }
            return
        }

        // Refuse unsupported next tracks cleanly without aborting current track playback
        let isNextSupported = Self.validateFormatWithoutReading(for: track).isSupported
        guard isNextSupported else {
            clearPreloadInFlight()
            preloadQueue.async {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
            }
            return
        }

        preloadTargetRequest.store(request, ordering: .releasing)
        let preloadTarget = self.preloadTargetRequest
        let preloadFinished = self.preloadFinishedRequest
        let preloadGen = self.preloadGeneration
        let wakeCondition = self.decodeWakeCondition
        let currentTrackForTransition = self.currentTrack
        let transitionConfig = self.transitionIntelligenceSettings
        stream.chooseCrossfade(enabled: crossfadeEnabled, durationSeconds: crossfadeDurationSeconds)
        let accessResolver = self.securityScopedAccessResolver
        preloadQueue.async { [weak self] in
            var installed = false
            defer {
                preloadFinished.store(request, ordering: .releasing)
                if installed || preloadTarget.load(ordering: .acquiring) == request {
                    wakeCondition.lock()
                    wakeCondition.broadcast()
                    wakeCondition.unlock()
                }
            }
            guard wantedNextSong.load(ordering: .acquiring) == request else { return }
            let nextAccessLease = accessResolver?(track.filePath)
            var leaseTransferredToStream = false
            defer {
                if !leaseTransferredToStream {
                    nextAccessLease?()
                }
            }
            let url = URL(fileURLWithPath: track.filePath)
            guard Self.validateFormat(at: url, trackFormat: track.format).isSupported else {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
                return
            }
            do {
                let nextDec = try AudioDecoderFactory.open(
                    track: track, decimationFactor: .fitting(dsdRate: track.sampleRate, outputRate: stream.outputSampleRate)
                )
                guard wantedNextSong.load(ordering: .acquiring) == request else {
                    nextDec.close()
                    return
                }
                var computedPlan: SweetFadePlan? = nil
                var nextStartFrame: Int64 = 0
                if (transitionConfig.sweetFadesEnabled || transitionConfig.skipSilenceEnabled),
                   let current = currentTrackForTransition,
                   current.cueSheetPath == nil,
                   track.cueSheetPath == nil {
                    let currentLease = accessResolver?(current.filePath)
                    let fromEnv = try? TransitionIntelligence.analyzeEnvelope(
                        at: URL(fileURLWithPath: current.filePath),
                        silenceThresholdDb: transitionConfig.silenceThresholdDb
                    )
                    currentLease?()
                    let toEnv = try? TransitionIntelligence.analyzeEnvelope(
                        at: url,
                        silenceThresholdDb: transitionConfig.silenceThresholdDb
                    )
                    let plan = TransitionIntelligence.planTransition(
                        fromTrack: current,
                        toTrack: track,
                        fromEnvelope: fromEnv,
                        toEnvelope: toEnv,
                        settings: transitionConfig
                    )
                    computedPlan = plan
                    if plan.trimIncomingLeadingSeconds > 0.05,
                       (nextDec.format.durationSeconds <= 0 || plan.trimIncomingLeadingSeconds + 2.0 < nextDec.format.durationSeconds) {
                        let targetFrame = max(0, Int64(clamped: (plan.trimIncomingLeadingSeconds * max(1.0, nextDec.format.sampleRate)).rounded()))
                        if (try? nextDec.seek(toFrame: targetFrame)) != nil {
                            nextStartFrame = targetFrame
                        }
                    }
                    // Measuring both songs takes a while, and the queue may have changed meanwhile.
                    guard wantedNextSong.load(ordering: .acquiring) == request else {
                        nextDec.close()
                        return
                    }
                    if transitionConfig.sweetFadesEnabled {
                        stream.applyCrossfade(planned: (plan.shouldCrossfade, plan.overlapSeconds))
                    } else {
                        stream.applyCrossfade()
                    }
                } else {
                    stream.applyCrossfade()
                }
                stream.setPreloadedNext(
                    track: track,
                    decoder: nextDec,
                    sweetFadePlan: computedPlan,
                    startFrame: nextStartFrame,
                    nextAccessRelease: nextAccessLease
                )
                leaseTransferredToStream = true
                installed = true
                let nextPreload = preloadGen.load(ordering: .acquiring) &+ 1
                preloadGen.store(nextPreload, ordering: .releasing)
            } catch {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
                guard triesAgain else { return }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    // Another song, a stop or a practice loop came meanwhile.
                    guard let self,
                          self.wantedNextSong.load(ordering: .acquiring) == request,
                          self.activeStreamBox.current() === stream else { return }
                    self.preloadNextTrack(self.songToFollow, triesAgain: false)
                }
            }
        }
    }

    /// Applies per-route `EQSettings` live to the real-time DSP render path (zero glitches).
    public func applyEQSettings(_ settings: EQSettings) {
        let profile = settings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }
        equalizerDSP.updateConfiguration(
            enabled: settings.isEnabled,
            sampleRate: configuredOutputSampleRate,
            preampDb: settings.preampDb,
            graphicGainsDb: settings.graphicGainsDb,
            parametricBands: settings.parametricBands,
            headphoneProfile: profile
        )
        crossfeedDSP.configure(
            preset: settings.crossfeedPreset,
            sampleRate: configuredOutputSampleRate
        )
        refreshFormatSnapshotDSPStages()
    }

    /// Applies Wave 4 Stereo Channel Matrix (balance, mono fold-down, stereo width, phase invert, headroom).
    public func applyStereoMatrixSettings(_ settings: StereoMatrixSettings) {
        stereoMatrixDSP.configure(settings)
        refreshFormatSnapshotDSPStages()
    }

    /// Applies Wave 4 Partitioned FFT Convolution settings (wet/dry mix, trim, auto-normalize, enable).
    public func applyConvolutionSettings(_ settings: ConvolutionSettings) {
        convolutionEngine.updateSettings(settings)
        syncAlgorithmicDelayFrames()
        refreshFormatSnapshotDSPStages()
    }

    /// Loads an impulse response file (`.wav`, `.aiff`, `.caf`) off the audio thread and swaps cleanly.
    public func loadImpulseResponse(at url: URL) throws -> LoadedImpulseInfo {
        let lease = securityScopedAccessResolver?(url.path)
        defer { lease?() }
        convolutionEngine.updateSampleRate(configuredOutputSampleRate)
        let info = try convolutionEngine.loadImpulseFile(at: url)
        syncAlgorithmicDelayFrames()
        refreshFormatSnapshotDSPStages()
        return info
    }

    public func clearImpulseResponse() {
        convolutionEngine.clearImpulse()
        syncAlgorithmicDelayFrames()
        refreshFormatSnapshotDSPStages()
    }

    private func syncAlgorithmicDelayFrames() {
        let active = convolutionEngine.isAudioThreadActive || convolutionEngine.currentSettings.isEffectivelyActive
        let delayMs = active ? convolutionEngine.latencyMilliseconds : 0.0
        renderContext?.setAlgorithmicDelayFrames(Int(clamped: (delayMs * configuredOutputSampleRate / 1000.0).rounded()))
    }

    /// Updates playback speed (`0.5x...2.0x`) and pitch-preservation mode (WSOLA vs varispeed).
    public func setPlaybackRate(_ rate: Double, preservePitch: Bool? = nil) {
        let clamped = max(0.5, min(2.0, rate))
        let nextPitch = preservePitch ?? self.preservePitch
        let changed = abs(clamped - self.playbackRate) > 0.001 || nextPitch != self.preservePitch
        // Read before the speed changes: the place is counted from the start of the song or the last jump at one speed.
        let place = currentPlaybackTimeSeconds
        self.playbackRate = clamped
        self.preservePitch = nextPitch
        desiredPlaybackRateBits.store(clamped.bitPattern, ordering: .releasing)
        desiredPreservePitch.store(nextPitch, ordering: .releasing)
        renderContext?.playbackRateBits.store(clamped.bitPattern, ordering: .releasing)
        refreshFormatSnapshotDSPStages()

        if changed, currentTrack != nil {
            decodeAgain(from: place)
        }
    }

    // MARK: - Wave M Rehearsal Transport & Bench Session Controls

    /// Updates active library identity, clearing transient bench history and cancelling any active practice schedule.
    public func setLibraryID(_ id: UUID) {
        benchProbe.setLibraryID(id)
        disarmPracticeInternal(resetDrive: true)
        activeStreamBox.current()?.setLoopRange(startSeconds: nil, endSeconds: nil)
        updateDecodeStreamCrossfade()
        refreshFormatSnapshotDSPStages()
    }

    public func applyDrive(_ drive: PracticeDrive) async throws -> DriveRatios {
        let ratios = try practiceController.apply(drive)
        let place = currentPlaybackTimeSeconds
        practiceDrive = drive
        armedTrainingPlan = nil
        practicePassIndex = 0
        effectivePracticeRatios = ratios
        livePracticeBox.update(session: practiceController.session, bypassed: false, bumpRevision: true)
        renderContext?.playbackRateBits.store(max(0.5, min(2.0, ratios.effectiveMediaRate)).bitPattern, ordering: .releasing)
        refreshFormatSnapshotDSPStages()
        if currentTrack != nil, activeStreamBox.current() != nil {
            decodeAgain(from: place)
        }
        return ratios
    }

    public func arm(loop: TrackPracticeLoop, plan: TrainingPlan?) async throws {
        guard let track = currentTrack, !isOpeningSong else { throw BenchError.unavailable }
        try practiceController.arm(loop: loop, plan: plan, track: track)
        armedPracticeLoop = loop
        armedTrainingPlan = plan
        practicePassIndex = 0
        effectivePracticeRatios = try RehearsalMath.ratios(for: practiceController.drive)
        livePracticeBox.update(session: practiceController.session, bypassed: false, bumpRevision: true)
        let request = changeWantedNextSong()
        clearPreloadInFlight()
        if let stream = activeStreamBox.current() {
            stream.clearPreloadedNext()
            let wantedNextSong = self.wantedNextSong
            preloadQueue.async {
                guard wantedNextSong.load(ordering: .acquiring) == request else { return }
                stream.clearPreloadedNext()
            }
            stream.updateCrossfade(enabled: false, durationSeconds: crossfadeDurationSeconds)
            stream.setLoopRange(startSeconds: loop.startSeconds, endSeconds: loop.endSeconds)
            seek(to: loop.startSeconds)
        }
        refreshFormatSnapshotDSPStages()
    }

    public func disarm() async {
        disarmPracticeInternal(resetDrive: false)
        if let stream = activeStreamBox.current() {
            stream.setLoopRange(startSeconds: nil, endSeconds: nil)
            stream.updateCrossfade(enabled: crossfadeEnabled, durationSeconds: crossfadeDurationSeconds)
            if currentTrack != nil {
                decodeAgainFromHere()
            }
            if !isPrivateAuditionActive, armedPracticeLoop == nil, let next = songToFollow {
                preloadNextTrack(next)
            }
        }
        refreshFormatSnapshotDSPStages()
    }

    public func boundaries() -> AsyncStream<PassBoundary> {
        practiceController.boundaries()
    }

    /// Restores unity rate/pitch and disarms any active rehearsal loop or ramp in one action.
    public func restorePracticePlayback() async {
        disarmPracticeInternal(resetDrive: true)
        if let stream = activeStreamBox.current() {
            stream.setLoopRange(startSeconds: nil, endSeconds: nil)
            stream.updateCrossfade(enabled: crossfadeEnabled, durationSeconds: crossfadeDurationSeconds)
            if currentTrack != nil {
                decodeAgainFromHere()
            }
            if !isPrivateAuditionActive, armedPracticeLoop == nil, let next = songToFollow {
                preloadNextTrack(next)
            }
        }
        refreshFormatSnapshotDSPStages()
    }

    private func disarmPracticeInternal(resetDrive: Bool) {
        if resetDrive {
            practiceController.resetAll()
            practiceDrive = .unity
        } else {
            practiceController.disarm()
        }
        armedPracticeLoop = nil
        armedTrainingPlan = nil
        practicePassIndex = 0
        if let ratios = try? RehearsalMath.ratios(for: practiceController.drive) {
            effectivePracticeRatios = ratios
        } else {
            effectivePracticeRatios = DriveRatios(
                coupledResampleRatio: 1.0,
                stretchRatio: 1.0,
                effectiveMediaRate: 1.0,
                appliedPitchCents: 0.0,
                isUnity: true
            )
        }
        livePracticeBox.update(session: practiceController.session, bypassed: false, bumpRevision: true)
    }

    private func ensurePrivateReplayOutputRunning(sampleRate: Double) throws {
        let targetRate = max(8_000.0, sampleRate)
        if enableAudioSession {
            activateAudioSessionIfNeeded(preferredSampleRate: targetRate)
        }
        try ensureAudioGraphConfigured(outputSampleRate: targetRate)
        if audioEngine?.isRunning != true {
            guard startAudioEngineIfNeeded() else {
                throw SonoKeepError.audioEngineError(String(localized: "Unable to start audio output for private preview."))
            }
            isPrivateOnlyEngineRunning = true
        } else if status != .playing {
            isPrivateOnlyEngineRunning = true
        }
        startPollTimer()
    }

    private func cleanupPrivateReplayOutputIfIdle() {
        guard isPrivateOnlyEngineRunning, status != .playing else { return }
        isPrivateOnlyEngineRunning = false
        audioEngine?.pause()
        stopPollTimer()
    }

    /// Documented internal Wave M test hook for mobile integration tests (`MobileWaveMTests`):
    /// seeds a headless `MobileAudioRenderContext` wired to this engine's `ProbeSlabs`, `PrivatePCMSource`,
    /// and `PracticeRampController` without touching `AVAudioSession` or hardware output.
    public func configureWaveMTestingContext(
        track: Track,
        sampleRate: Double = 48_000.0,
        generation: UInt64 = 1
    ) {
        currentTrack = track
        currentTrackDuration = track.effectiveDurationSeconds
        currentGeneration = generation
        configuredOutputSampleRate = max(8_000.0, sampleRate)
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 65_536)
        let ctx = MobileAudioRenderContext(
            ringBuffer: ring,
            equalizerDSP: equalizerDSP,
            nightContourDSP: nightContourDSP,
            replayGainProcessor: replayGainProcessor,
            crossfeedDSP: crossfeedDSP,
            stereoMatrixDSP: stereoMatrixDSP,
            convolutionEngine: convolutionEngine,
            clippingDetector: clippingDetector,
            outputSampleRate: configuredOutputSampleRate,
            playbackRate: effectivePracticeRatios.effectiveMediaRate,
            auditionLinearGain: currentAuditionLinearGain,
            fineTrimLinearGain: currentFineDigitalTrimLinearGain,
            pauseFadeMilliseconds: pauseFadeMilliseconds,
            probeSlabs: probeSlabs,
            privatePCMSource: privatePCMSource
        )
        ctx.resetForNewStream(generation: generation, originRingFrame: 0, baseSeconds: 0.0)
        ctx.isPlayingFlag.store(true, ordering: .releasing)
        renderContext = ctx
        status = .playing
        benchProbe.reset(track: track.id, generation: generation)
    }

    /// Documented internal Wave M test hook: drives one render block through the headless mobile render
    /// context and drains resulting POD practice markers on `@MainActor`.
    @discardableResult
    public func renderWaveMTestingBlock(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Bool {
        guard let ctx = renderContext else { return false }
        let renderedPrivate = ctx.render(left: left, right: right, frameCount: frameCount)
        drainRenderEventsAndUpdateProgress()
        return renderedPrivate
    }

    /// Returns human-readable labels for every active DSP stage in the mobile signal path.
    public func activeDSPStageLabels() -> [String] {
        var labels: [String] = []
        if currentFormatSnapshot.channels > 2 {
            labels.append(String(localized: "Surround to Stereo"))
        }
        if currentFormatSnapshot.replayGainDB != nil {
            labels.append("ReplayGain")
        }
        if !isPrivateAuditionActive && abs(auditionGainTrimDb) >= 0.005 {
            labels.append(String(localized: "Audition Trim \(shownNumber("%+.2f", auditionGainTrimDb)) dB"))
        }
        if equalizerDSP.isEqualizerActive {
            labels.append(String(localized: "Equalizer"))
        }
        if equalizerDSP.isHeadphoneCorrectionActive {
            labels.append(String(localized: "Headphone Correction"))
        }
        if nightContourDSP.isAudioThreadActive || nightContourSettings.isEffectivelyActive {
            labels.append(String(localized: "Night Contour"))
        }
        // Switched on is not enough: without a loaded file nothing is changed.
        if convolutionEngine.isAudioThreadActive {
            labels.append(String(localized: "Convolution (\(convolutionEngine.currentSettings.effectiveDisplayName))"))
        }
        if stereoMatrixDSP.currentSettings.isEffectivelyActive {
            labels.append(String(localized: "Stereo Matrix (\(stereoMatrixDSP.currentSettings.activeSummary))"))
        }
        if crossfeedDSP.isActive {
            labels.append(String(localized: "Crossfeed"))
        }
        // The same condition as in `applyDSPChainOnAudioThread` and `ReplayGainProcessor.processLimiterStereo`.
        let raisesLevel = (currentFormatSnapshot.replayGainDB ?? 0) > 0.001 || (!isPrivateAuditionActive && abs(auditionGainTrimDb) >= 0.005)
            || equalizerDSP.isEffectivelyActive || nightContourDSP.isAudioThreadActive || convolutionEngine.isAudioThreadActive
            || stereoMatrixDSP.currentSettings.isEffectivelyActive || crossfeedDSP.isActive
            || (!isPrivateAuditionActive && renderContext?.isCrossfadeAudible == true)
        if replayGainSettings.preventClipping, raisesLevel {
            labels.append(String(localized: "Peak Limiter"))
        }
        if fineDigitalTrimDb <= -0.005 {
            labels.append(String(localized: "Fine Trim \(shownNumber("%.1f", fineDigitalTrimDb)) dB"))
        }
        if practiceController.session.active {
            let hasRate = abs(effectivePracticeRatios.effectiveMediaRate - 1.0) > 1e-6
            let hasPitch = effectivePracticeRatios.appliedPitchCents != 0.0
            if hasRate && hasPitch {
                let prefix = practiceDrive.mode == .tape ? String(localized: "Tape") : String(localized: "Practice")
                labels.append(shownNumber("%@ %.3g× (%+.2f¢)", prefix, effectivePracticeRatios.effectiveMediaRate, effectivePracticeRatios.appliedPitchCents))
            } else if hasPitch {
                labels.append(String(localized: "Pitch Tuning (\(shownNumber("%+.2f", effectivePracticeRatios.appliedPitchCents))¢)"))
            } else if hasRate {
                labels.append(String(localized: "Speed \(shownNumber("%.3g", effectivePracticeRatios.effectiveMediaRate))×"))
            }
        } else if abs(playbackRate - 1.0) >= 0.001 {
            labels.append(String(localized: "Speed \(shownNumber("%.4g", playbackRate))×"))
        }
        if !isPrivateAuditionActive, let ctx = renderContext {
            if ctx.isCrossfadeAudible {
                labels.append(String(localized: "Crossfade"))
            }
            if ctx.isSleepFading {
                labels.append(String(localized: "Sleep Timer"))
            }
        }
        return labels
    }

    private func refreshFormatSnapshotDSPStages() {
        currentFormatSnapshot = MobileEngineFormatSnapshot(
            codecName: currentFormatSnapshot.codecName,
            bitDepth: currentFormatSnapshot.bitDepth,
            sampleRateHz: currentFormatSnapshot.sampleRateHz,
            decodedSampleRateHz: currentFormatSnapshot.decodedSampleRateHz,
            isFloatingPoint: currentFormatSnapshot.isFloatingPoint,
            channels: currentFormatSnapshot.channels,
            outputSampleRateHz: configuredOutputSampleRate,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: currentFormatSnapshot.replayGainDB,
            isDSDSource: currentFormatSnapshot.isDSDSource,
            dsdRateLabel: currentFormatSnapshot.dsdRateLabel,
            activeDSPStages: activeDSPStageLabels()
        )
    }

    public static func preferredPCMOutputSampleRate(for track: Track) -> Double {
        if track.format == .dsf || track.format == .dff {
            if track.sampleRate >= 5_644_800 {
                return 176_400.0
            }
            return 88_200.0
        }
        return track.sampleRate >= 8_000 ? Double(track.sampleRate) : 48_000.0
    }

    /// The decoder's own word size is not the file's: MP3 and AAC store no bit depth, so theirs is 0.
    private nonisolated static func sourceBitDepth(of track: Track, decoded: Int) -> Int {
        if track.format.isDSD { return 1 }
        guard let stored = track.storedBitDepth else { return 0 }
        return decoded > 0 ? decoded : stored
    }

    private nonisolated static func dsdRateLabel(for track: Track) -> String {
        DSDRate.name(track.sampleRate)
    }

    /// Configures whether playback stops cleanly (with gentle fade out) at the end of the current song.
    public func setStopAtEndOfCurrentTrack(_ stop: Bool, fadeOutSeconds: Double = 2.0) {
        stopAtEndOfCurrentTrack = stop
        endOfTrackFadeOutSeconds = max(0.0, min(15.0, fadeOutSeconds))
        activeStreamBox.current()?.setStopAtEndOfCurrentTrack(stop, fadeOutSeconds: endOfTrackFadeOutSeconds)
    }

    /// Starts a smooth fade-out directly on the real-time audio thread for countdown sleep timers.
    public func beginSleepFadeOut(durationSeconds: Double = 5.0) {
        isSleepFading = renderContext != nil
        renderContext?.beginSleepFade(durationSeconds: durationSeconds)
    }

    public func cancelSleepFadeOut() {
        isSleepFading = false
        renderContext?.cancelSleepFade()
        setStopAtEndOfCurrentTrack(false)
    }

    /// The song was heard to its end and nothing follows it. Going on means starting a song from its beginning.
    public var hasPlayedToEnd: Bool {
        guard let ctx = renderContext, currentTrack != nil, !isOpeningSong, !isSeeking else { return false }
        return ctx.decoderFinishedFlag.load(ordering: .acquiring) && ctx.ringBuffer.availableToRead == 0
    }

    /// The music ended because the rest of the song could not be read, not because the song was over.
    public var brokeOffBeforeTheEnd: Bool {
        renderContext?.readFailedFlag.load(ordering: .acquiring) ?? false
    }

    /// Current playback elapsed position in seconds from the real-time render frame counter.
    public var currentPlaybackTimeSeconds: Double {
        if isSeeking {
            return pendingSeekTargetSeconds
        }
        return renderContext?.currentPlaybackSeconds() ?? 0.0
    }

    /// Approximate ring buffer PCM memory footprint in bytes (for memory verification tests).
    public var ringBufferMemoryFootprintBytes: Int {
        renderContext?.ringBuffer.memoryFootprintBytes ?? 0
    }

    /// Applies the live DSP chain (ReplayGain -> EQ -> Convolution -> Stereo Matrix -> Crossfeed -> Brickwall Limiter)
    /// directly onto test buffers using the engine's exact DSP processors.
    public func processDSPForTesting(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        equalizerDSP.resetImmediate()
        nightContourDSP.resetImmediate()
        replayGainProcessor.resetImmediate()
        crossfeedDSP.resetImmediate()
        convolutionEngine.reset()
        replayGainProcessor.processGainStereo(left: left, right: right, frameCount: frameCount)
        let auditionGain = currentAuditionLinearGain
        let auditionGainActive = abs(auditionGain - 1.0) > 1e-6
        if auditionGainActive {
            for i in 0..<frameCount {
                left[i] *= auditionGain
                right[i] *= auditionGain
            }
        }
        equalizerDSP.processStereo(left: left, right: right, frameCount: frameCount)
        nightContourDSP.processStereo(left: left, right: right, frameCount: frameCount)
        convolutionEngine.processStereo(left: left, right: right, frameCount: frameCount)
        stereoMatrixDSP.processStereo(left: left, right: right, frameCount: frameCount)
        crossfeedDSP.processStereo(left: left, right: right, frameCount: frameCount)
        clippingDetector.observeStereo(left: left, right: right, frameCount: frameCount)
        // Turning a song down needs no limiter. In a blind test it would then sit in the way of only one of the two songs.
        let dspActive = (auditionGainActive && currentAuditionLinearGain > 1)
            || equalizerDSP.isEffectivelyActive
            || nightContourDSP.isAudioThreadEngaged
            || convolutionEngine.isAudioThreadEngaged
            || stereoMatrixDSP.isAudioThreadEngaged
            || crossfeedDSP.isActive
        replayGainProcessor.processLimiterStereo(
            left: left,
            right: right,
            frameCount: frameCount,
            dspActive: dspActive
        )
        let fineTrim = currentFineDigitalTrimLinearGain
        if abs(fineTrim - 1.0) > 1e-6 {
            for i in 0..<frameCount {
                left[i] *= fineTrim
                right[i] *= fineTrim
            }
        }
        refreshClippingMetrics()
    }

    // MARK: - Private Background Decode Pump

    /// Tells the audio thread at which frame of the buffer the next song begins, so that its loudness and its name change
    /// exactly there. Called on the decode queue, before the frames themselves are written.
    private nonisolated static func announce(
        _ transitions: [MobileGaplessTransition],
        writtenFrom writeOriginFrame: UInt64,
        generation: UInt64,
        context: MobileAudioRenderContext,
        gains: LiveReplayGainSettingsBox,
        pending: MobilePendingTransitionsBox,
        speed: PlaybackSpeedDSP
    ) {
        guard !transitions.isEmpty else { return }
        let outRate = context.outputSampleRate
        let (rgSettings, isSeqAlbum) = gains.snapshot()
        for transition in transitions where !transition.isLoopWrap {
            let rg = ReplayGainProcessor.compute(
                track: transition.nextTrack,
                settings: rgSettings,
                isSequentialAlbumPlayback: isSeqAlbum,
                channels: transition.nextFormat.channels
            )
            let isDSD = (transition.nextTrack.format == .dsf || transition.nextTrack.format == .dff)
            let dsdLabel = isDSD ? dsdRateLabel(for: transition.nextTrack) : nil
            let snapshot = MobileEngineFormatSnapshot(
                codecName: transition.nextFormat.codecName.isEmpty
                    ? transition.nextTrack.format.displayName
                    : transition.nextFormat.codecName,
                bitDepth: sourceBitDepth(of: transition.nextTrack, decoded: transition.nextFormat.bitDepth),
                sampleRateHz: isDSD
                    ? (transition.nextTrack.sampleRate > 0 ? transition.nextTrack.sampleRate : 2_822_400)
                    : Int(clamped: transition.nextFormat.sampleRate.rounded()),
                decodedSampleRateHz: transition.nextFormat.sampleRate,
                isFloatingPoint: transition.nextFormat.isFloatingPoint,
                channels: transition.nextFormat.channels,
                outputSampleRateHz: outRate,
                audioSessionSampleRateHz: outRate,
                replayGainDB: rg.isActive ? rg.appliedGainDb : nil,
                isDSDSource: isDSD,
                dsdRateLabel: dsdLabel,
                activeDSPStages: []
            )
            let markerID = pending.register(
                track: transition.nextTrack,
                format: snapshot
            )
            // At another speed the next song is heard after everything the time-scaler still holds.
            let boundaryOffset = speed.isIdentity
                ? transition.frameOffsetInBlock
                : Int((Double(speed.bufferedInputFrameCount + transition.frameOffsetInBlock) / speed.currentRate).rounded())
            let boundaryFrame = writeOriginFrame &+ UInt64(max(0, boundaryOffset))
            let marker = MobileGaplessSegmentMarker(
                ringFrame: boundaryFrame,
                markerID: markerID,
                generation: generation,
                trackStartSeconds: transition.nextStartSeconds,
                replayGainLinear: rg.isActive ? rg.linearGain : 1.0,
                replayGainBypassed: !rg.isActive,
                preventClipping: rgSettings.preventClipping,
                sampleRate: outRate,
                wasCrossfaded: transition.wasCrossfaded
            )
            _ = context.segmentQueue.push(marker)
        }
    }

    /// The time-scaler holds back up to 80 ms of the last song, which nothing would push out any more. At the end of
    /// the music the ring is nearly empty, so there is room.
    private nonisolated static func writeRest(of speedDSP: PlaybackSpeedDSP, to ring: MobileGaplessRingBuffer) {
        guard speedDSP.bufferedInputFrameCount > 0 else { return }
        var left: [Float] = []
        var right: [Float] = []
        let frames = speedDSP.flush(outLeft: &left, outRight: &right)
        guard frames > 0 else { return }
        _ = ring.write(left: left, right: right, frameCount: frames)
    }

    private func startBackgroundDecodeLoop(
        generation: UInt64,
        stream: MobileGaplessDecoderStream,
        context: MobileAudioRenderContext
    ) {
        let loopActive = decodeLoopActive
        let cancelGen = decodeCancelGeneration
        let preloadGen = preloadGeneration
        let preloadTarget = preloadTargetRequest
        let preloadFinished = preloadFinishedRequest
        let wakeCount = decodeLoopWakeCount
        let wakeCondition = decodeWakeCondition
        let rgBox = liveRGBox
        let transitionsBox = pendingTransitionsBox
        let speedDSP = decodeSpeedDSP
        let speedRateBits = desiredPlaybackRateBits
        let speedPitchFlag = desiredPreservePitch
        let practiceBox = livePracticeBox
        let decodePractice = decodePracticeBox

        decodeQueue.async { [weak self] in
            loopActive.store(true, ordering: .releasing)
            defer { loopActive.store(false, ordering: .releasing) }

            let chunkFrames = 4096
            var bufL = [Float](repeating: 0, count: chunkFrames)
            var bufR = [Float](repeating: 0, count: chunkFrames)
            var stretchedL: [Float] = []
            var stretchedR: [Float] = []
            let outRate = context.outputSampleRate
            let lowWatermarkFree = max(chunkFrames, context.ringBuffer.capacityFrames / 3)

            while cancelGen.load(ordering: .acquiring) == generation {
                let observedPreloadGen = preloadGen.load(ordering: .acquiring)
                let free = context.ringBuffer.availableToWrite
                // After a jump or skip the old music keeps its room until the device asks for its next block. Waiting for that
                // room here could take longer than the first piece of the new music lasts, so a third of a second goes in
                // now. The rest stays free for the first piece of another jump.
                let isNewMusicShort = context.ringBuffer.isFlushPending && free >= 4 * chunkFrames
                    && context.ringBuffer.availableToRead < context.ringBuffer.capacityFrames / 8
                if free < lowWatermarkFree, !isNewMusicShort {
                    // Ring buffer is comfortably filled (>66% of 2.5s); wait on condition variable so
                    // steady-state playback uses <=5 wakeups/sec and paused playback uses 0 wakeups/sec.
                    wakeCondition.lock()
                    if cancelGen.load(ordering: .acquiring) == generation {
                        if context.isPlayingFlag.load(ordering: .acquiring) {
                            // At 352.8 kHz and more the first music after a jump is over in less than a fifth of a second.
                            _ = wakeCondition.wait(until: Date().addingTimeInterval(context.ringBuffer.isFlushPending ? 0.01 : 0.20))
                        } else {
                            wakeCondition.wait()
                        }
                        wakeCount.store(wakeCount.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
                    }
                    wakeCondition.unlock()
                    continue
                }

                let practiceSnap = practiceBox.snapshot()
                if !practiceSnap.bypassed && practiceSnap.session.active {
                    // Reserve POD marker capacity before reading/emitting corresponding PCM.
                    if context.practiceMarkerAvailableCapacity < 8 {
                        wakeCondition.lock()
                        if cancelGen.load(ordering: .acquiring) == generation {
                            _ = wakeCondition.wait(until: Date().addingTimeInterval(0.02))
                        }
                        wakeCondition.unlock()
                        continue
                    }

                    do {
                        if decodePractice.processor == nil
                            || decodePractice.generation != generation
                            || decodePractice.revision != practiceSnap.revision {
                            decodePractice.processor = try PracticePassProcessor(
                                session: practiceSnap.session,
                                trackID: stream.currentTrack.id,
                                sampleRate: outRate,
                                generation: generation,
                                start: decodePractice.mediaCursor
                            )
                            decodePractice.generation = generation
                            decodePractice.revision = practiceSnap.revision
                            speedDSP.reset()
                        }

                        let toDecode = min(chunkFrames, max(64, free / 4))
                        let result = try bufL.withUnsafeMutableBufferPointer { lPtr in
                            try bufR.withUnsafeMutableBufferPointer { rPtr in
                                try stream.readStereoFrames(
                                    left: lPtr.baseAddress!,
                                    right: rPtr.baseAddress!,
                                    maxFrames: toDecode
                                )
                            }
                        }

                        guard cancelGen.load(ordering: .acquiring) == generation else {
                            break
                        }

                        let wraps = result.transitions.filter(\.isLoopWrap).map(\.frameOffsetInBlock)
                        if let proc = decodePractice.processor {
                            var cursorRate = proc.currentEffectiveRate
                            try proc.process(
                                left: bufL,
                                right: bufR,
                                count: result.frames,
                                wraps: wraps,
                                eof: result.reachedEOF
                            ) { pcm, marker in
                                guard !pcm.left.isEmpty else { return }
                                let total = pcm.left.count
                                if var m = marker {
                                    while context.practiceMarkerAvailableCapacity < 1 {
                                        guard cancelGen.load(ordering: .acquiring) == generation else { return }
                                        wakeCondition.lock()
                                        if cancelGen.load(ordering: .acquiring) == generation {
                                            _ = wakeCondition.wait(until: Date().addingTimeInterval(0.01))
                                        }
                                        wakeCondition.unlock()
                                    }
                                    m.emittedFrame = context.ringBuffer.currentWriteFrame
                                    _ = context.enqueuePracticeLoopMarker(m)
                                    decodePractice.mediaCursor = m.sourceMediaSeconds
                                    cursorRate = m.effectiveRate
                                } else {
                                    cursorRate = proc.currentEffectiveRate
                                }
                                var written = 0
                                while written < total && cancelGen.load(ordering: .acquiring) == generation {
                                    let step = pcm.left.withUnsafeBufferPointer { lPtr in
                                        pcm.right.withUnsafeBufferPointer { rPtr in
                                            context.ringBuffer.write(
                                                left: lPtr.baseAddress!.advanced(by: written),
                                                right: rPtr.baseAddress!.advanced(by: written),
                                                frameCount: total - written
                                            )
                                        }
                                    }
                                    if step > 0 {
                                        written += step
                                    } else {
                                        wakeCondition.lock()
                                        if cancelGen.load(ordering: .acquiring) == generation {
                                            _ = wakeCondition.wait(until: Date().addingTimeInterval(0.02))
                                        }
                                        wakeCondition.unlock()
                                    }
                                }
                                decodePractice.mediaCursor += (Double(written) * cursorRate) / max(1.0, outRate)
                            }
                        }

                        if result.reachedEOF {
                            context.decoderFinishedFlag.store(true, ordering: .releasing)
                            break
                        }
                    } catch {
                        context.readFailedFlag.store(true, ordering: .releasing)
                        context.decoderFinishedFlag.store(true, ordering: .releasing)
                        let message = error.localizedDescription
                        Task { @MainActor [weak self] in
                            guard let self, self.currentGeneration == generation else { return }
                            self.onError?(message)
                        }
                        break
                    }
                    continue
                }

                if decodePractice.processor != nil {
                    decodePractice.reset()
                }

                // Speed or pitch changed after the beginning of this song had been read. What the time-scaler still holds is
                // heard first. It was dropped, which was a jump of 70 ms with a click.
                let currentRate = Double(bitPattern: speedRateBits.load(ordering: .acquiring))
                let currentPitch = speedPitchFlag.load(ordering: .acquiring)
                if abs(currentRate - speedDSP.currentRate) > 0.001 || currentPitch != speedDSP.isPitchPreserved {
                    if speedDSP.restarts(rate: currentRate, preservePitch: currentPitch, sampleRate: outRate) {
                        Self.writeRest(of: speedDSP, to: context.ringBuffer)
                    }
                    speedDSP.configure(rate: currentRate, preservePitch: currentPitch, sampleRate: outRate)
                }

                let toDecode = min(chunkFrames, free)
                let writeOriginFrame = context.ringBuffer.currentWriteFrame

                do {
                    let result = try bufL.withUnsafeMutableBufferPointer { lPtr in
                        try bufR.withUnsafeMutableBufferPointer { rPtr in
                            try stream.readStereoFrames(
                                left: lPtr.baseAddress!,
                                right: rPtr.baseAddress!,
                                maxFrames: toDecode
                            )
                        }
                    }

                    guard cancelGen.load(ordering: .acquiring) == generation else {
                        break
                    }

                    context.noteCrossfade(isRunning: stream.isCrossfading, blockStart: writeOriginFrame, blockFrames: result.frames)
                    context.noteEndOfSongFade(isRunning: stream.isFadingOutAtEnd, blockStart: writeOriginFrame, blockFrames: result.frames)

                    // Enqueue any sample-accurate gapless/crossfade segment markers BEFORE writing frames
                    Self.announce(
                        result.transitions, writtenFrom: writeOriginFrame, generation: generation,
                        context: context, gains: rgBox, pending: transitionsBox, speed: speedDSP
                    )

                    if result.frames > 0 {
                        if speedDSP.isIdentity {
                            var written = 0
                            while written < result.frames && cancelGen.load(ordering: .acquiring) == generation {
                                let step = bufL.withUnsafeBufferPointer { lPtr in
                                    bufR.withUnsafeBufferPointer { rPtr in
                                        context.ringBuffer.write(
                                            left: lPtr.baseAddress!.advanced(by: written),
                                            right: rPtr.baseAddress!.advanced(by: written),
                                            frameCount: result.frames - written
                                        )
                                    }
                                }
                                if step > 0 {
                                    written += step
                                } else {
                                    wakeCondition.lock()
                                    if cancelGen.load(ordering: .acquiring) == generation {
                                        _ = wakeCondition.wait(until: Date().addingTimeInterval(0.05))
                                    }
                                    wakeCondition.unlock()
                                }
                            }
                        } else {
                            let stretchedFrames = bufL.withUnsafeBufferPointer { lPtr in
                                bufR.withUnsafeBufferPointer { rPtr in
                                    speedDSP.process(
                                        inputLeft: lPtr.baseAddress!,
                                        inputRight: rPtr.baseAddress!,
                                        inputFrames: result.frames,
                                        outLeft: &stretchedL,
                                        outRight: &stretchedR
                                    )
                                }
                            }
                            var written = 0
                            while written < stretchedFrames && cancelGen.load(ordering: .acquiring) == generation {
                                let step = stretchedL.withUnsafeBufferPointer { lPtr in
                                    stretchedR.withUnsafeBufferPointer { rPtr in
                                        context.ringBuffer.write(
                                            left: lPtr.baseAddress!.advanced(by: written),
                                            right: rPtr.baseAddress!.advanced(by: written),
                                            frameCount: stretchedFrames - written
                                        )
                                    }
                                }
                                if step > 0 {
                                    written += step
                                } else {
                                    wakeCondition.lock()
                                    if cancelGen.load(ordering: .acquiring) == generation {
                                        _ = wakeCondition.wait(until: Date().addingTimeInterval(0.05))
                                    }
                                    wakeCondition.unlock()
                                }
                            }
                        }
                    }

                    if result.reachedEOF {
                        // The next song may still be opening, and after one shorter than the buffer it is only named once
                        // that one is heard. As long as there is sound left (or paused while a preload is in flight) it can
                        // follow without a gap.
                        let isPlaying = context.isPlayingFlag.load(ordering: .acquiring)
                        let targetReq = preloadTarget.load(ordering: .acquiring)
                        let preloadBusy = targetReq != 0 && preloadFinished.load(ordering: .acquiring) != targetReq
                        let waitForBuffer = context.ringBuffer.availableToRead > Int(outRate * 0.2)
                        // At another speed the time-scaler still holds about 70 ms, which have to follow before the sound
                        // runs out. With the screen off the device asks for that much at once.
                        let shortest = speedDSP.bufferedInputFrameCount > 0 ? 0.2 : 0.02
                        let waitForPreload = preloadBusy && (!isPlaying || context.ringBuffer.availableToRead > Int(outRate * shortest))
                        if waitForBuffer || waitForPreload {
                            wakeCondition.lock()
                            if cancelGen.load(ordering: .acquiring) == generation {
                                if context.isPlayingFlag.load(ordering: .acquiring) {
                                    _ = wakeCondition.wait(until: Date().addingTimeInterval(waitForPreload ? 0.01 : 0.05))
                                    wakeCount.store(wakeCount.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
                                } else {
                                    let nowTarget = preloadTarget.load(ordering: .acquiring)
                                    let stillBusy = nowTarget != 0 && preloadFinished.load(ordering: .acquiring) != nowTarget
                                    if preloadGen.load(ordering: .acquiring) == observedPreloadGen,
                                       (waitForBuffer || stillBusy) {
                                        wakeCondition.wait()
                                        wakeCount.store(wakeCount.load(ordering: .relaxed) &+ 1, ordering: .relaxed)
                                    }
                                }
                            }
                            wakeCondition.unlock()
                            continue
                        }
                        Self.writeRest(of: speedDSP, to: context.ringBuffer)
                        context.decoderFinishedFlag.store(true, ordering: .releasing)
                        break
                    }
                } catch {
                    context.readFailedFlag.store(true, ordering: .releasing)
                    context.decoderFinishedFlag.store(true, ordering: .releasing)
                    let message = error.localizedDescription
                    Task { @MainActor [weak self] in
                        guard let self, self.currentGeneration == generation else { return }
                        self.onError?(message)
                    }
                    break
                }
            }
        }
    }

    // MARK: - Private AVAudioEngine & AVAudioSession Lifecycle

    private func ensureAudioGraphConfigured(outputSampleRate: Double) throws {
        let clampedRate = max(8_000.0, outputSampleRate)
        // The rate of the existing graph counts: `configuredOutputSampleRate` also follows a DAC that is plugged in while
        // nothing plays, and music decoded for the new rate would run too slowly or too fast through the old graph.
        if let engine = audioEngine,
           let ctx = renderContext,
           abs(ctx.outputSampleRate - clampedRate) < 1.0 {
            configuredOutputSampleRate = clampedRate
            if !engine.isRunning {
                engine.prepare()
            }
            return
        }

        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil

        let capacity = MobileGaplessRingBuffer.recommendedCapacityFrames(
            forSampleRate: clampedRate,
            targetSeconds: 2.5
        )
        let ring = MobileGaplessRingBuffer(
            capacityPowerOfTwo: capacity,
            fadeFrames: Int(clampedRate * Self.cutFadeSeconds)
        )
        let ctx = MobileAudioRenderContext(
            ringBuffer: ring,
            equalizerDSP: equalizerDSP,
            nightContourDSP: nightContourDSP,
            replayGainProcessor: replayGainProcessor,
            crossfeedDSP: crossfeedDSP,
            stereoMatrixDSP: stereoMatrixDSP,
            convolutionEngine: convolutionEngine,
            clippingDetector: clippingDetector,
            outputSampleRate: clampedRate,
            playbackRate: practiceController.session.active ? effectivePracticeRatios.effectiveMediaRate : playbackRate,
            auditionLinearGain: currentAuditionLinearGain,
            fineTrimLinearGain: currentFineDigitalTrimLinearGain,
            pauseFadeMilliseconds: pauseFadeMilliseconds,
            probeSlabs: probeSlabs,
            privatePCMSource: privatePCMSource
        )
        self.renderContext = ctx
        self.configuredOutputSampleRate = clampedRate

        guard let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: clampedRate,
            channels: 2,
            interleaved: false
        ) else {
            throw SonoKeepError.audioEngineError(String(localized: "Unable to create stereo Float32 AVAudioFormat at \(String(clampedRate)) Hz."))
        }

        let meter = telemetryTap
        let node = AVAudioSourceNode(format: stereoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let count = Int(frameCount)
            guard abl.count >= 2,
                  let rawL = abl[0].mData,
                  let rawR = abl[1].mData else {
                for buf in abl {
                    if let data = buf.mData {
                        memset(data, 0, Int(buf.mDataByteSize))
                    }
                }
                return noErr
            }
            let leftPtr = rawL.assumingMemoryBound(to: Float.self)
            let rightPtr = rawR.assumingMemoryBound(to: Float.self)
            let renderedPrivate = ctx.render(left: leftPtr, right: rightPtr, frameCount: count)
            if !renderedPrivate && meter.isObserverActive {
                meter.pushAudioThread(left: leftPtr, right: rightPtr, frameCount: count, sampleRate: clampedRate, isDoP: false)
            }
            return noErr
        }

        let engine = AVAudioEngine()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: stereoFormat)
        engine.prepare()

        self.audioEngine = engine
        self.sourceNode = node
    }

    private func rebuildAudioEngineKeepingRenderContext() throws {
        guard let ctx = renderContext else { return }
        let clampedRate = ctx.outputSampleRate
        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil

        guard let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: clampedRate,
            channels: 2,
            interleaved: false
        ) else {
            throw SonoKeepError.audioEngineError(String(localized: "Unable to create stereo Float32 AVAudioFormat at \(String(clampedRate)) Hz."))
        }

        let meter = telemetryTap
        let node = AVAudioSourceNode(format: stereoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let count = Int(frameCount)
            guard abl.count >= 2,
                  let rawL = abl[0].mData,
                  let rawR = abl[1].mData else {
                for buf in abl {
                    if let data = buf.mData {
                        memset(data, 0, Int(buf.mDataByteSize))
                    }
                }
                return noErr
            }
            let leftPtr = rawL.assumingMemoryBound(to: Float.self)
            let rightPtr = rawR.assumingMemoryBound(to: Float.self)
            let renderedPrivate = ctx.render(left: leftPtr, right: rightPtr, frameCount: count)
            if !renderedPrivate && meter.isObserverActive {
                meter.pushAudioThread(left: leftPtr, right: rightPtr, frameCount: count, sampleRate: clampedRate, isDoP: false)
            }
            return noErr
        }

        let engine = AVAudioEngine()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: stereoFormat)
        engine.prepare()

        self.audioEngine = engine
        self.sourceNode = node
    }

    @discardableResult
    private func startAudioEngineIfNeeded() -> Bool {
        guard let engine = audioEngine else { return false }
        if engine.isRunning { return true }
        renderContext?.outputWillStart()
        do {
            try engine.start()
            return true
        } catch {
            #if targetEnvironment(simulator)
            // In headless Simulator unit tests without audio hardware, keep logical playback non-crashing
            // while surfacing real hardware failures when audio session is active.
            if !enableAudioSession {
                return true
            }
            #endif
            // The output may have changed while the music was paused, and the graph is still connected in the old format.
            if (try? rebuildAudioEngineKeepingRenderContext()) != nil, let rebuilt = audioEngine, (try? rebuilt.start()) != nil {
                return true
            }
            // Right after a call the output can still be taken for a moment. The second attempt reports it.
            if !isTryingToResumeAfterInterruption {
                onError?(Self.outputProblem([sessionActivationError, error].compactMap { $0 }))
            }
            return false
        }
    }

    /// What to say when the sound output does not start.
    public nonisolated static func outputProblem(_ errors: [Error]) -> String {
        let inUse: Set<Int> = [
            AVAudioSession.ErrorCode.insufficientPriority.rawValue,
            AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
            AVAudioSession.ErrorCode.isBusy.rawValue
        ]
        if errors.contains(where: { inUse.contains(($0 as NSError).code) }) {
            return String(localized: "A call or another app is using the sound. Press Play again when it has ended.")
        }
        return String(localized: "Playback couldn't start on the current audio output. Try again.")
    }

    private func reapplyPreferredHardwareSampleRateIfNeeded() {
        guard enableAudioSession,
              !isPrivateAuditionActive,
              (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones),
              let track = currentTrack else {
            refreshFormatSnapshotDSPStages()
            return
        }
        let desired = matchUSBDACSampleRate ? Self.preferredPCMOutputSampleRate(for: track) : 48_000.0
        try? AVAudioSession.sharedInstance().setPreferredSampleRate(desired)
        let sessionRate = AVAudioSession.sharedInstance().sampleRate
        if sessionRate >= 8_000.0 && abs(sessionRate - configuredOutputSampleRate) >= 1.0 {
            reconfigureForHardwareSampleRateChange(newSampleRate: sessionRate)
        } else {
            refreshFormatSnapshotDSPStages()
        }
    }

    private func configureAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        } catch {
            try? session.setCategory(.playback, mode: .default, options: [])
        }
        try? session.setPreferredIOBufferDuration(isBackgroundPlaybackMode ? 0.040 : 0.012)
    }

    private func activateAudioSessionIfNeeded(preferredSampleRate: Double) {
        let session = AVAudioSession.sharedInstance()
        configureAudioSessionIfNeeded()
        if preferredSampleRate >= 44_100 {
            try? session.setPreferredSampleRate(preferredSampleRate)
        }
        do {
            try session.setActive(true)
            sessionActivationError = nil
        } catch {
            sessionActivationError = error
        }
    }

    private func resolvedOutputSampleRate(fallbackTrackRate: Double) -> Double {
        if enableAudioSession {
            let sessionRate = AVAudioSession.sharedInstance().sampleRate
            if sessionRate >= 8_000.0 {
                return sessionRate
            }
        }
        return fallbackTrackRate >= 8_000.0 ? fallbackTrackRate : 48_000.0
    }

    private func installSessionObservers() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        routeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleRouteChangeNotification(reasonRaw: reasonRaw)
            }
        }

        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruptionNotification(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }

        resetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        }

        engineConfigObserver = nc.addObserver(
            forName: Notification.Name.AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let changedEngine = notification.object as? AVAudioEngine
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let changedEngine, let currentEngine = self.audioEngine, changedEngine !== currentEngine {
                    return
                }
                self.handleEngineConfigurationChange()
            }
        }
    }

    /// Recovers cleanly when iOS stops `AVAudioEngine` due to AirPlay handoff, Bluetooth HFP↔A2DP
    /// profile switches, or async USB-C DAC configuration changes (prevents permanent silent stall).
    public func handleEngineConfigurationChange() {
        // The sound system was started anew and the song is about to be opened again. Without an engine to start, this
        // would take it for paused, and it would be opened silent.
        guard renderContext != nil else { return }
        if enableAudioSession {
            refreshCurrentRoute(notify: true)
            let sessionRate = AVAudioSession.sharedInstance().sampleRate
            if !isPrivateAuditionActive && sessionRate >= 8_000.0 && abs(sessionRate - configuredOutputSampleRate) >= 1.0 {
                reconfigureForHardwareSampleRateChange(newSampleRate: sessionRate)
                return
            }
        }

        let shouldBeRunning = (status == .playing) || (isPrivateOnlyEngineRunning && privatePCMSource.isActive)
        guard shouldBeRunning else { return }

        if audioEngine?.isRunning != true {
            if enableAudioSession {
                let targetRate = lockedPrivateAuditionSampleRateHz ?? configuredOutputSampleRate
                activateAudioSessionIfNeeded(preferredSampleRate: targetRate)
            }
            if let engine = audioEngine {
                engine.prepare()
                renderContext?.outputWillStart()
                if (try? engine.start()) == nil {
                    try? rebuildAudioEngineKeepingRenderContext()
                    if !startAudioEngineIfNeeded(), status == .playing {
                        renderContext?.isPlayingFlag.store(false, ordering: .releasing)
                        status = .paused
                        stopPollTimer()
                    }
                }
            } else {
                try? rebuildAudioEngineKeepingRenderContext()
                if !startAudioEngineIfNeeded(), status == .playing {
                    renderContext?.isPlayingFlag.store(false, ordering: .releasing)
                    status = .paused
                    stopPollTimer()
                }
            }
        }
    }

    /// Processes an `AVAudioSession.routeChangeNotification` (also callable directly from unit tests).
    public func handleRouteChangeNotification(reasonRaw: UInt?) {
        let reason = reasonRaw.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
        lastRouteChangeReason = reason
        defer { lastRouteChangeReason = nil }

        if reason == .oldDeviceUnavailable {
            // Pause cleanly on headphone unplug or Bluetooth disconnect
            benchProbe.stopListening()
            if isInterrupted { outputLeftDuringInterruption = true }
            if status == .playing || status == .loading {
                pause()
            }
            onHeadphonesUnplugged?()
        }
        resetClippingCounter()
        benchProbe.reset(track: currentTrack?.id, generation: currentGeneration)
        refreshCurrentRoute(notify: true)

        // If a USB-C DAC or wired device changed the hardware sample rate, reconfigure DSP & graph cleanly.
        if enableAudioSession {
            if !isPrivateAuditionActive,
               matchUSBDACSampleRate,
               (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones),
               let track = currentTrack {
                let desired = Self.preferredPCMOutputSampleRate(for: track)
                try? AVAudioSession.sharedInstance().setPreferredSampleRate(desired)
            } else if isPrivateAuditionActive, let lockedRate = lockedPrivateAuditionSampleRateHz {
                try? AVAudioSession.sharedInstance().setPreferredSampleRate(lockedRate)
            }
            let sessionRate = AVAudioSession.sharedInstance().sampleRate
            if !isPrivateAuditionActive && sessionRate >= 8_000.0 && abs(sessionRate - configuredOutputSampleRate) >= 1.0 {
                reconfigureForHardwareSampleRateChange(newSampleRate: sessionRate)
            } else {
                refreshFormatSnapshotDSPStages()
                if status == .playing && audioEngine?.isRunning == false {
                    handleEngineConfigurationChange()
                }
            }
        }
    }

    /// Reconfigures DSP sample rates and rebuilds the audio graph cleanly when hardware output rate changes
    /// (for example when plugging in a 96 kHz or 192 kHz USB-C DAC mid-playback).
    public func reconfigureForHardwareSampleRateChange(newSampleRate: Double) {
        let clamped = max(8_000.0, newSampleRate)
        if isOpeningSong {
            // `currentTrack` is still the song before, and starting that one again would push the wanted song aside.
            outputRateWhileOpening = clamped
            return
        }
        equalizerDSP.sampleRate = clamped
        nightContourDSP.setSampleRate(clamped)
        crossfeedDSP.sampleRate = clamped

        guard abs(clamped - configuredOutputSampleRate) >= 1.0 else {
            convolutionEngine.updateSampleRate(clamped)
            refreshFormatSnapshotDSPStages()
            return
        }
        resetClippingCounter()
        benchProbe.reset(track: currentTrack?.id, generation: currentGeneration)

        // A song that has ended stays ended. The next start builds the graph for the new rate.
        guard let track = currentTrack, status != .stopped else {
            configuredOutputSampleRate = clamped
            refreshFormatSnapshotDSPStages()
            return
        }

        let wasPrivate = isPrivateAuditionActive
        let savedTrimDb = auditionGainTrimDb
        Task { @MainActor [weak self] in
            guard let self, self.currentTrack?.id == track.id, self.status != .stopped else { return }
            if self.isOpeningSong {
                self.outputRateWhileOpening = clamped
                return
            }
            let resumePlaying = (self.status == .playing) && !self.isInterrupted
            let latestTime = self.currentPlaybackTimeSeconds
            let latestNext = wasPrivate ? nil : self.songToFollow
            try? await self.playInternal(
                track: self.withPlaceNow(track),
                nextTrack: latestNext,
                startAtSeconds: latestTime,
                startPaused: !resumePlaying,
                privateAudition: wasPrivate,
                auditionGainTrimDb: savedTrimDb,
                preserveInterruptionState: true
            )
        }
    }

    /// Processes an `AVAudioSession.interruptionNotification` (also callable directly from unit tests).
    public func handleInterruptionNotification(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        switch type {
        case .began:
            benchProbe.stopListening()
            // A second call during the first one finds the music paused already.
            let wasPlaying = status == .playing || (status == .loading && !opensPaused)
                || (isInterrupted && wasPlayingBeforeInterruption)
            if !isInterrupted { outputLeftDuringInterruption = false }
            isInterrupted = true
            if status == .playing || status == .loading {
                pause()
                onInterruptionStateChanged?(true)
            }
            wasPlayingBeforeInterruption = wasPlaying
        case .ended:
            let options = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            if !options.contains(.shouldResume) { interruptionsEndedInSilence += 1 }
            let isOnSpeakerNow = outputLeftDuringInterruption && currentRouteKind == .speaker
            let goesOn = wasPlayingBeforeInterruption && options.contains(.shouldResume) && !isOnSpeakerNow
            wasPlayingBeforeInterruption = false
            outputLeftDuringInterruption = false
            isInterrupted = false
            if goesOn && status != .playing { resumeAfterInterruption() }
        @unknown default:
            break
        }
    }

    /// Marks an already-active interruption so playback resumes automatically if iOS ends it with `.shouldResume`.
    public func resumeWhenCurrentInterruptionEnds() {
        guard isInterrupted, !outputLeftDuringInterruption else { return }
        wasPlayingBeforeInterruption = true
    }

    private func resumeAfterInterruption() {
        isTryingToResumeAfterInterruption = true
        resume()
        isTryingToResumeAfterInterruption = false
        if status == .playing || (isOpeningSong && !opensPaused) {
            onInterruptionStateChanged?(false)
            return
        }
        resumeRetry?.cancel()
        resumeRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, !self.isInterrupted, self.status == .paused else { return }
            self.resume()
            if self.status == .playing { self.onInterruptionStateChanged?(false) }
        }
    }

    func handleMediaServicesReset() {
        // While a song is opened, `currentTrack` is still the one before, which must not come back.
        let resetGeneration = currentGeneration
        let opening = isOpeningSong ? openingSong : nil
        let savedTrack = opening?.track ?? currentTrack
        let savedTime = opening.map { seekWhileOpening ?? $0.seconds } ?? currentPlaybackTimeSeconds
        let wasPrivate = isPrivateAuditionActive
        let savedTrimDb = auditionGainTrimDb
        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        renderContext = nil
        isPrivateOnlyEngineRunning = false
        benchProbe.reset(track: savedTrack?.id, generation: currentGeneration)
        configureAudioSessionIfNeeded()
        refreshCurrentRoute(notify: true)
        if let track = savedTrack {
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.currentGeneration == resetGeneration, self.status != .stopped else {
                    self.onMediaServicesReset?()
                    return
                }
                let resumePlaying = (opening == nil ? (self.status == .playing) : !self.opensPaused) && !self.isInterrupted
                let latestTime = opening != nil ? (self.seekWhileOpening ?? savedTime) : savedTime
                let latestNext = wasPrivate ? nil : self.songToFollow
                try? await self.playInternal(
                    track: self.withPlaceNow(track),
                    nextTrack: latestNext,
                    startAtSeconds: latestTime,
                    startPaused: !resumePlaying,
                    privateAudition: wasPrivate,
                    auditionGainTrimDb: savedTrimDb,
                    preserveInterruptionState: true
                )
                self.onMediaServicesReset?()
            }
        } else {
            onMediaServicesReset?()
        }
    }

    /// Refreshes detected route from `AVAudioSession` and notifies `onRouteChanged` if changed or requested.
    public func refreshCurrentRoute(notify: Bool) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let detected = Self.classifyRoute(outputs: outputs)
        applyDetectedRoute(kind: detected.kind, name: detected.name, forceNotify: notify)
    }

    /// Allows tests and observers to inject a detected output route cleanly.
    public func applyDetectedRoute(kind: AudioOutputRouteKind, name: String, forceNotify: Bool = true) {
        let changed = (currentRouteKind != kind || currentRouteName != name)
        currentRouteKind = kind
        currentRouteName = name
        if changed || forceNotify {
            onRouteChanged?(kind, name)
            onRouteChangedWithReason?(kind, name, lastRouteChangeReason)
        }
    }

    // MARK: - MainActor Render Event & Progress Poll

    private func startPollTimer() {
        guard pollTimer == nil else { return }
        let interval: TimeInterval = isBackgroundPlaybackMode ? 0.75 : 0.10
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.drainRenderEventsAndUpdateProgress()
            }
        }
        timer.tolerance = isBackgroundPlaybackMode ? 0.20 : 0.02
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func updateShownFades(_ context: MobileAudioRenderContext) {
        let fades = [context.isCrossfadeAudible, context.isSleepFading]
        guard fades != shownFades else { return }
        shownFades = fades
        refreshFormatSnapshotDSPStages()
        onRunningFadesChanged?()
    }

    /// The next song is heard now, after the one before without a gap.
    private func showNextSong(_ event: MobileRenderEvent) {
        if let info = consumePendingTransition(markerID: event.markerID) {
            resetClippingCounter()
            currentTrack = withPlaceNow(info.track)
            requestedNextSong = nil
            currentFormatSnapshot = info.format
            let hydrated = MobileEngineFormatSnapshot(
                codecName: info.format.codecName,
                bitDepth: info.format.bitDepth,
                sampleRateHz: info.format.sampleRateHz,
                decodedSampleRateHz: info.format.decodedSampleRateHz,
                isFloatingPoint: info.format.isFloatingPoint,
                channels: info.format.channels,
                outputSampleRateHz: configuredOutputSampleRate,
                audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
                replayGainDB: info.format.replayGainDB,
                isDSDSource: info.format.isDSDSource,
                dsdRateLabel: info.format.dsdRateLabel,
                activeDSPStages: activeDSPStageLabels()
            )
            currentFormatSnapshot = hydrated
            // The settings may have changed since this song's gain was worked out, seconds ago.
            reapplyCurrentTrackReplayGain()
            let dur = activeStreamBox.current()?.currentTrackDurationSeconds ?? info.track.effectiveDurationSeconds
            currentTrackDuration = dur > 0 ? dur : info.track.effectiveDurationSeconds
            if !isPrivateAuditionActive {
                onGaplessTrackAdvanced?(info.track, currentFormatSnapshot)
            }
        }
    }

    /// A pause ends the regular look at what the audio thread has reported. When the next song is heard already, that song
    /// is the one that is paused and saved.
    private func collectSongChange(from context: MobileAudioRenderContext) {
        guard !isSeeking, !isOpeningSong else { return }
        while let event = context.eventQueue.peek(),
              event.generation != currentGeneration || event.kind == .segmentAdvanced {
            _ = context.eventQueue.pop()
            if event.generation == currentGeneration { showNextSong(event) }
        }
    }

    private func drainRenderEventsAndUpdateProgress() {
        if privatePCMSource.consumeNaturalCompletion() {
            benchProbe.stopListening()
            cleanupPrivateReplayOutputIfIdle()
            onPrivatePreviewCompleted?()
        }

        guard !isSeeking else { return }
        guard let ctx = renderContext else { return }

        while let event = ctx.eventQueue.pop() {
            guard event.generation == currentGeneration else { continue }
            switch event.kind {
            case .none:
                break
            case .segmentAdvanced:
                showNextSong(event)
            case .streamCompleted:
                stopPollTimer()
                status = .stopped
                resetClippingCounter()
                updateShownFades(ctx)
                if isPrivateAuditionActive {
                    onPrivateAuditionStreamCompleted?()
                    if status == .stopped && !privatePCMSource.isActive && audioEngine?.isRunning == true {
                        pauseEngineAfterFade(milliseconds: Self.cutFadeSeconds * 1000.0)
                    }
                } else {
                    onStreamCompleted?()
                }
                return
            case .sleepFadeFinished:
                guard isSleepFading else {
                    // The timer has stopped the music already, or was called off. An old report must not undo Play.
                    if status == .playing {
                        ctx.isPlayingFlag.store(true, ordering: .releasing)
                        signalDecodeWake()
                    }
                    break
                }
                isSleepFading = false
                stopPollTimer()
                status = .paused
                resetClippingCounter()
                updateShownFades(ctx)
                onSleepFadeFinished?()
                return
            case .practiceWrap:
                // Practice loop wrap never triggers track completion, next track, or scrobble.
                break
            }
        }

        if practiceController.drain(ctx.practiceMarkerOutQueue, generation: currentGeneration, trackID: currentTrack?.id) {
            practicePassIndex = practiceController.passIndex
            if let updated = try? RehearsalMath.ratios(for: practiceController.drive) {
                effectivePracticeRatios = updated
                refreshFormatSnapshotDSPStages()
            }
        }

        updateShownFades(ctx)

        if status == .playing {
            refreshClippingMetrics()
            let elapsed = ctx.currentPlaybackSeconds()
            // Guard against missed/dropped completion events or resuming an already-drained stream
            let decoderDone = ctx.decoderFinishedFlag.load(ordering: .acquiring)
            let ringDrained = ctx.ringBuffer.availableToRead == 0
            let renderHalted = !ctx.isPlayingFlag.load(ordering: .acquiring)
            if decoderDone && ringDrained && (renderHalted || (currentTrackDuration > 0 && elapsed >= currentTrackDuration - 0.02)) {
                stopPollTimer()
                status = .stopped
                resetClippingCounter()
                if isPrivateAuditionActive {
                    onPrivateAuditionStreamCompleted?()
                    if status == .stopped && !privatePCMSource.isActive && audioEngine?.isRunning == true {
                        pauseEngineAfterFade(milliseconds: Self.cutFadeSeconds * 1000.0)
                    }
                } else {
                    onStreamCompleted?()
                }
                return
            }
            if isPrivateAuditionActive {
                onPrivateAuditionProgressUpdated?(elapsed, currentTrackDuration)
            } else {
                onProgressUpdated?(elapsed, currentTrackDuration)
            }
        }
    }

    // MARK: - Private Helpers

    private func updateDecodeStreamCrossfade() {
        let effectiveEnabled = crossfadeEnabled && (armedPracticeLoop == nil)
        activeStreamBox.current()?.updateCrossfade(enabled: effectiveEnabled, durationSeconds: crossfadeDurationSeconds)
    }

    private func reapplyCurrentTrackReplayGain() {
        guard !isPrivateAuditionActive, let track = currentTrack else { return }
        let rg = ReplayGainProcessor.compute(
            track: track,
            settings: replayGainSettings,
            isSequentialAlbumPlayback: isSequentialAlbumPlayback,
            channels: currentFormatSnapshot.channels
        )
        replayGainProcessor.configure(
            computation: rg,
            preventClipping: replayGainSettings.preventClipping,
            sampleRate: configuredOutputSampleRate,
            immediate: false
        )
        currentFormatSnapshot = MobileEngineFormatSnapshot(
            codecName: currentFormatSnapshot.codecName,
            bitDepth: currentFormatSnapshot.bitDepth,
            sampleRateHz: currentFormatSnapshot.sampleRateHz,
            decodedSampleRateHz: currentFormatSnapshot.decodedSampleRateHz,
            isFloatingPoint: currentFormatSnapshot.isFloatingPoint,
            channels: currentFormatSnapshot.channels,
            outputSampleRateHz: currentFormatSnapshot.outputSampleRateHz,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: rg.isActive ? rg.appliedGainDb : nil,
            isDSDSource: currentFormatSnapshot.isDSDSource,
            dsdRateLabel: currentFormatSnapshot.dsdRateLabel
        )
        refreshFormatSnapshotDSPStages()
    }

    private func consumePendingTransition(
        markerID: UInt64
    ) -> (track: Track, format: MobileEngineFormatSnapshot)? {
        pendingTransitionsBox.consume(markerID: markerID)
    }

    private func clearPendingTransitions() {
        pendingTransitionsBox.clear()
    }
}
#endif
