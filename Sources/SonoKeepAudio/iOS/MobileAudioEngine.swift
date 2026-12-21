#if os(iOS)
import Foundation
import AVFoundation
import AudioToolbox
import os
import SonoKeepCore
import SonoKeepMetadata

/// Describes a sample-accurate transition between two tracks inside `MobileGaplessDecoderStream`.
public struct MobileGaplessTransition: Sendable, Equatable {
    public let frameOffsetInBlock: Int
    public let finishedTrack: Track
    public let nextTrack: Track
    public let nextFormat: DecodedAudioFormat
    public let wasCrossfaded: Bool

    public init(
        frameOffsetInBlock: Int,
        finishedTrack: Track,
        nextTrack: Track,
        nextFormat: DecodedAudioFormat,
        wasCrossfaded: Bool
    ) {
        self.frameOffsetInBlock = frameOffsetInBlock
        self.finishedTrack = finishedTrack
        self.nextTrack = nextTrack
        self.nextFormat = nextFormat
        self.wasCrossfaded = wasCrossfaded
    }
}

/// Real-time format & output route snapshot emitted by `MobileAudioEngine`.
public struct MobileEngineFormatSnapshot: Sendable, Equatable {
    public let codecName: String
    public let bitDepth: Int
    public let sampleRateHz: Int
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
    private var primaryOutputFramesProduced: Int64 = 0

    private var nextTrack: Track?
    private var nextDecoder: (any PCMStreamDecoder)?
    private var nextResampler: StreamingStereoResampler?

    private var crossfadeEnabled: Bool
    private var crossfadeDurationSeconds: Double
    private var crossfadeActive: Bool = false
    private var crossfadeFramesTotal: Int64 = 0
    private var crossfadeFramesElapsed: Int64 = 0

    private var stopAtEndOfCurrentTrack: Bool = false
    private var endOfTrackFadeOutSeconds: Double = 0.0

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
        crossfadeDurationSeconds: Double = 4.0
    ) {
        self.outputSampleRate = max(8_000.0, outputSampleRate)
        self.primaryTrack = track
        self.primaryDecoder = decoder
        self.primaryResampler = StreamingStereoResampler(
            inputRate: decoder.format.sampleRate,
            outputRate: self.outputSampleRate
        )
        self.crossfadeEnabled = crossfadeEnabled
        self.crossfadeDurationSeconds = max(0.0, min(12.0, crossfadeDurationSeconds))
    }

    public var currentTrack: Track {
        lock.lock()
        defer { lock.unlock() }
        return primaryTrack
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

    public var preloadedNextTrack: Track? {
        lock.lock()
        defer { lock.unlock() }
        return nextTrack
    }

    public func updateCrossfade(enabled: Bool, durationSeconds: Double) {
        lock.lock()
        crossfadeEnabled = enabled
        crossfadeDurationSeconds = max(0.0, min(12.0, durationSeconds))
        if !enabled {
            crossfadeActive = false
            crossfadeFramesTotal = 0
            crossfadeFramesElapsed = 0
        }
        lock.unlock()
    }

    public func setStopAtEndOfCurrentTrack(_ stop: Bool, fadeOutSeconds: Double = 2.0) {
        lock.lock()
        stopAtEndOfCurrentTrack = stop
        endOfTrackFadeOutSeconds = max(0.0, min(8.0, fadeOutSeconds))
        if stop {
            crossfadeActive = false
            crossfadeFramesTotal = 0
            crossfadeFramesElapsed = 0
        }
        lock.unlock()
    }

    /// Preloads `track` and its already-opened decoder for zero-gap transition at EOF.
    public func setPreloadedNext(track: Track, decoder: any PCMStreamDecoder) {
        lock.lock()
        let previousNext = nextDecoder
        nextTrack = track
        nextDecoder = decoder
        nextResampler = StreamingStereoResampler(
            inputRate: decoder.format.sampleRate,
            outputRate: outputSampleRate
        )
        crossfadeActive = false
        crossfadeFramesTotal = 0
        crossfadeFramesElapsed = 0
        lock.unlock()

        previousNext?.close()
    }

    public func clearPreloadedNext() {
        lock.lock()
        let previousNext = nextDecoder
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        crossfadeActive = false
        crossfadeFramesTotal = 0
        crossfadeFramesElapsed = 0
        lock.unlock()

        previousNext?.close()
    }

    public func seekPrimary(toSeconds seconds: Double) throws {
        lock.lock()
        defer { lock.unlock() }
        let clamped = max(0.0, seconds)
        try primaryDecoder.seek(toSeconds: clamped)
        primaryResampler.reset()
        primaryOutputFramesProduced = Int64((clamped * outputSampleRate).rounded())
        if crossfadeActive, let nDec = nextDecoder {
            try? nDec.seek(toFrame: 0)
            nextResampler?.reset()
        }
        crossfadeActive = false
        crossfadeFramesTotal = 0
        crossfadeFramesElapsed = 0
    }

    public func close() {
        lock.lock()
        let p = primaryDecoder
        let n = nextDecoder
        nextTrack = nil
        nextDecoder = nil
        nextResampler = nil
        lock.unlock()

        p.close()
        n?.close()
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

        while totalProduced < maxFrames {
            let remainingInRequest = maxFrames - totalProduced
            let dstL = left.advanced(by: totalProduced)
            let dstR = right.advanced(by: totalProduced)

            // Check whether smart crossfade should engage before primary EOF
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
                let primaryTotalFrames = primaryDecoder.format.totalFrames
                let primarySR = max(1.0, primaryDecoder.format.sampleRate)
                if primaryTotalFrames > 0 {
                    let remainingSourceFrames = max(0, primaryTotalFrames - primaryDecoder.currentFrame)
                    let remainingSec = Double(remainingSourceFrames) / primarySR
                    let trackDurationSec = Double(primaryTotalFrames) / primarySR
                    let effectiveXfadeSec = min(crossfadeDurationSeconds, trackDurationSec * 0.45)
                    if effectiveXfadeSec > 0.05 && remainingSec <= effectiveXfadeSec && remainingSec > 0.01 {
                        crossfadeActive = true
                        crossfadeFramesTotal = max(1, Int64((min(effectiveXfadeSec, remainingSec) * outputSampleRate).rounded()))
                        crossfadeFramesElapsed = 0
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
                        let fadeIn = Float(sin(progress * halfPi))
                        let pL = i < readP ? scratchPrimaryL[i] : 0.0
                        let pR = i < readP ? scratchPrimaryR[i] : 0.0
                        let nL = i < readN ? scratchNextL[i] : 0.0
                        let nR = i < readN ? scratchNextR[i] : 0.0
                        dstL[i] = max(-1.0, min(1.0, pL * fadeOut + nL * fadeIn))
                        dstR[i] = max(-1.0, min(1.0, pR * fadeOut + nR * fadeIn))
                    }
                    totalProduced += blendCount
                    primaryOutputFramesProduced += Int64(blendCount)
                    crossfadeFramesElapsed += Int64(blendCount)
                }

                if readP < targetBlendFrames || crossfadeFramesElapsed >= crossfadeFramesTotal {
                    let oldDecoder = primaryDecoder
                    let finished = primaryTrack
                    primaryTrack = nTrack
                    primaryDecoder = nDec
                    primaryResampler = nRes
                    primaryOutputFramesProduced = crossfadeFramesElapsed
                    nextTrack = nil
                    nextDecoder = nil
                    nextResampler = nil
                    crossfadeActive = false
                    crossfadeFramesTotal = 0
                    crossfadeFramesElapsed = 0
                    oldDecoder.close()

                    transitions.append(
                        MobileGaplessTransition(
                            frameOffsetInBlock: totalProduced,
                            finishedTrack: finished,
                            nextTrack: primaryTrack,
                            nextFormat: primaryDecoder.format,
                            wasCrossfaded: true
                        )
                    )
                }
                continue
            }

            // Standard primary read path (capped slightly before crossfade start if crossfade is armed)
            var chunkRequest = remainingInRequest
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
                let primaryTotalFrames = primaryDecoder.format.totalFrames
                let primarySR = max(1.0, primaryDecoder.format.sampleRate)
                if primaryTotalFrames > 0 {
                    let remainingSec = Double(max(0, primaryTotalFrames - primaryDecoder.currentFrame)) / primarySR
                    let effectiveXfadeSec = min(crossfadeDurationSeconds, (Double(primaryTotalFrames) / primarySR) * 0.45)
                    let secUntilXfade = remainingSec - effectiveXfadeSec
                    if secUntilXfade > 0.0 {
                        let framesUntilXfade = max(1, Int((secUntilXfade * outputSampleRate).rounded()))
                        chunkRequest = min(chunkRequest, framesUntilXfade)
                    }
                }
            }

            let readCount = try primaryResampler.readStereoFrames(
                from: primaryDecoder,
                left: dstL,
                right: dstR,
                maxOutputFrames: chunkRequest
            )

            if readCount > 0 {
                // Apply gentle end-of-song fade out when sleep timer "End of this song" is active
                if stopAtEndOfCurrentTrack && endOfTrackFadeOutSeconds > 0.05 {
                    applyEndOfTrackFadeIfNeeded(
                        left: dstL,
                        right: dstR,
                        frameCount: readCount
                    )
                }
                totalProduced += readCount
                primaryOutputFramesProduced += Int64(readCount)
                continue
            }

            // Primary track reached exact EOF!
            if !stopAtEndOfCurrentTrack,
               let nTrack = nextTrack,
               let nDec = nextDecoder,
               let nRes = nextResampler {
                // TRUE GAPLESS PROMOTION: zero silence frames, immediate continuation!
                let oldDecoder = primaryDecoder
                let finished = primaryTrack
                primaryTrack = nTrack
                primaryDecoder = nDec
                primaryResampler = nRes
                primaryOutputFramesProduced = 0
                nextTrack = nil
                nextDecoder = nil
                nextResampler = nil
                oldDecoder.close()

                transitions.append(
                    MobileGaplessTransition(
                        frameOffsetInBlock: totalProduced,
                        finishedTrack: finished,
                        nextTrack: primaryTrack,
                        nextFormat: primaryDecoder.format,
                        wasCrossfaded: false
                    )
                )
                continue
            }

            hitFinalEOF = true
            break
        }

        return (totalProduced, transitions, hitFinalEOF)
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

        let totalOutFrames = Int64((Double(totalSourceFrames) / sourceSR * outputSampleRate).rounded())
        let fadeFrames = max(1, Int64((endOfTrackFadeOutSeconds * outputSampleRate).rounded()))
        let fadeStartFrame = max(0, totalOutFrames - fadeFrames)
        let blockStartFrame = primaryOutputFramesProduced
        let blockEndFrame = blockStartFrame + Int64(frameCount)
        guard blockEndFrame > fadeStartFrame else { return }

        let invFade = 1.0 / Double(fadeFrames)
        for i in 0..<frameCount {
            let pos = blockStartFrame + Int64(i)
            if pos >= fadeStartFrame {
                let remaining = max(0.0, Double(totalOutFrames - pos) * invFade)
                // Smooth cosine fade out to 0.0
                let gain = Float(0.5 - 0.5 * cos(min(1.0, remaining) * Double.pi))
                left[i] *= gain
                right[i] *= gain
            }
        }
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
    let equalizerDSP: EqualizerDSP
    let replayGainProcessor: ReplayGainProcessor
    let crossfeedDSP: CrossfeedDSP
    let stereoMatrixDSP: StereoMatrixDSP
    let convolutionEngine: ConvolutionEngine

    let isPlayingFlag = CompatAtomicBool(false)
    let decoderFinishedFlag = CompatAtomicBool(false)
    let activeGeneration = CompatAtomicUInt64(0)
    let renderedRingFrame = CompatAtomicUInt64(0)
    let segmentOriginRingFrame = CompatAtomicUInt64(0)
    let segmentBaseSecondsBits = CompatAtomicUInt64(Double(0.0).bitPattern)
    let outputSampleRateBits = CompatAtomicUInt64(Double(48_000.0).bitPattern)
    let playbackRateBits = CompatAtomicUInt64(Double(1.0).bitPattern)
    let auditionGainLinearBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))

    // Sleep timer fade-out state (written via atomics from MainActor, consumed on RT audio thread)
    let sleepFadeRequested = CompatAtomicBool(false)
    let sleepFadeTotalFrames = CompatAtomicUInt64(0)

    // Audio-thread-exclusive state (never accessed concurrently)
    private var completedEventSentForGeneration: UInt64 = 0
    private var smoothMuteGain: Float = 0.0
    private var sleepFadeActiveOnAudioThread: Bool = false
    private var sleepFadeRemainingOnAudioThread: Int64 = 0
    private var sleepFadeTotalOnAudioThread: Int64 = 1

    init(
        ringBuffer: MobileGaplessRingBuffer,
        equalizerDSP: EqualizerDSP,
        replayGainProcessor: ReplayGainProcessor,
        crossfeedDSP: CrossfeedDSP,
        stereoMatrixDSP: StereoMatrixDSP,
        convolutionEngine: ConvolutionEngine,
        outputSampleRate: Double,
        playbackRate: Double = 1.0,
        auditionLinearGain: Float = 1.0
    ) {
        self.ringBuffer = ringBuffer
        self.equalizerDSP = equalizerDSP
        self.replayGainProcessor = replayGainProcessor
        self.crossfeedDSP = crossfeedDSP
        self.stereoMatrixDSP = stereoMatrixDSP
        self.convolutionEngine = convolutionEngine
        self.outputSampleRateBits.store(max(8_000.0, outputSampleRate).bitPattern, ordering: .releasing)
        self.playbackRateBits.store(max(0.5, min(2.0, playbackRate)).bitPattern, ordering: .releasing)
        let safeGain: Float = auditionLinearGain.isFinite ? max(0.0, auditionLinearGain) : 1.0
        self.auditionGainLinearBits.store(UInt64(safeGain.bitPattern), ordering: .releasing)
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
        let frames = max(1, Int64((max(0.2, durationSeconds) * outputSampleRate).rounded()))
        sleepFadeTotalFrames.store(UInt64(frames), ordering: .releasing)
        sleepFadeRequested.store(true, ordering: .releasing)
    }

    func cancelSleepFade() {
        sleepFadeRequested.store(false, ordering: .releasing)
        sleepFadeTotalFrames.store(0, ordering: .releasing)
    }

    func resetForNewStream(generation: UInt64, originRingFrame: UInt64, baseSeconds: Double) {
        activeGeneration.store(generation, ordering: .releasing)
        decoderFinishedFlag.store(false, ordering: .releasing)
        cancelSleepFade()
        setSegmentTiming(originRingFrame: originRingFrame, baseSeconds: baseSeconds)
        renderedRingFrame.store(originRingFrame, ordering: .releasing)
    }

    /// Real-time audio render method invoked by `AVAudioSourceNode` (and reusable directly in tests).
    func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }

        let playing = isPlayingFlag.load(ordering: .acquiring)
        let gen = activeGeneration.load(ordering: .acquiring)
        let sr = outputSampleRate

        // Handle newly requested sleep fade-out
        if sleepFadeRequested.exchange(false, ordering: .acquiringAndReleasing) {
            let total = Int64(sleepFadeTotalFrames.load(ordering: .acquiring))
            if total > 0 {
                sleepFadeActiveOnAudioThread = true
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
            left.update(repeating: 0.0, count: frameCount)
            right.update(repeating: 0.0, count: frameCount)
            return
        }

        var produced = 0
        while produced < frameCount {
            let chunkMax = frameCount - produced
            let currentRead = ringBuffer.currentReadFrame

            // Drop stale segment markers from older generations
            while let peeked = segmentQueue.peek(), peeked.generation != gen {
                _ = segmentQueue.pop()
            }

            // Apply any segment marker whose boundary has been reached
            while let peeked = segmentQueue.peek(),
                  peeked.generation == gen,
                  Int64(bitPattern: peeked.ringFrame &- currentRead) <= 0 {
                let marker = segmentQueue.pop()!
                applySegmentMarkerOnAudioThread(marker)
            }

            // Split read at the next upcoming segment marker so DSP updates sample-accurately
            var readLimit = chunkMax
            if let nextMarker = segmentQueue.peek(), nextMarker.generation == gen {
                let framesUntilMarker = Int64(bitPattern: nextMarker.ringFrame &- currentRead)
                if framesUntilMarker > 0 && framesUntilMarker < Int64(readLimit) {
                    readLimit = Int(framesUntilMarker)
                }
            }

            let dstL = left.advanced(by: produced)
            let dstR = right.advanced(by: produced)
            let got = ringBuffer.read(left: dstL, right: dstR, frameCount: readLimit)

            if got > 0 {
                applyDSPChainOnAudioThread(left: dstL, right: dstR, frameCount: got)
                produced += got
                renderedRingFrame.store(ringBuffer.currentReadFrame, ordering: .releasing)
            } else {
                // Zero-fill underrun or stream completion tail
                let tail = frameCount - produced
                dstL.update(repeating: 0.0, count: tail)
                dstR.update(repeating: 0.0, count: tail)
                produced = frameCount

                if decoderFinishedFlag.load(ordering: .acquiring) && completedEventSentForGeneration != gen {
                    completedEventSentForGeneration = gen
                    isPlayingFlag.store(false, ordering: .releasing)
                    _ = eventQueue.push(MobileRenderEvent(kind: .streamCompleted, generation: gen))
                }
                break
            }
        }

        // Apply click-free 12 ms play/pause envelope
        let targetMute: Float = playing ? 1.0 : 0.0
        if abs(smoothMuteGain - targetMute) > 1e-5 {
            let rampFrames = max(1.0, 0.012 * sr)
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

        // Apply smooth sleep timer fade-out envelope
        if sleepFadeActiveOnAudioThread {
            let invTotal = 1.0 / Double(max(1, sleepFadeTotalOnAudioThread))
            for i in 0..<frameCount {
                if sleepFadeRemainingOnAudioThread > 0 {
                    let frac = Double(sleepFadeRemainingOnAudioThread) * invTotal
                    let gain = Float(0.5 - 0.5 * cos(min(1.0, max(0.0, frac)) * Double.pi))
                    left[i] *= gain
                    right[i] *= gain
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
                _ = eventQueue.push(MobileRenderEvent(kind: .sleepFadeFinished, generation: gen))
            }
        }
    }

    @inline(__always)
    private func applySegmentMarkerOnAudioThread(_ marker: MobileGaplessSegmentMarker) {
        replayGainProcessor.applyOnAudioThread(
            linearGain: marker.replayGainLinear,
            bypassed: marker.replayGainBypassed,
            preventClipping: marker.preventClipping,
            sampleRate: marker.sampleRate
        )
        segmentOriginRingFrame.store(marker.ringFrame, ordering: .releasing)
        segmentBaseSecondsBits.store(marker.trackStartSeconds.bitPattern, ordering: .releasing)
        _ = eventQueue.push(
            MobileRenderEvent(
                kind: .segmentAdvanced,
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
        let auditionGain = currentAuditionLinearGain
        let auditionGainActive = abs(auditionGain - 1.0) > 1e-6
        if auditionGainActive {
            for i in 0..<frameCount {
                left[i] *= auditionGain
                right[i] *= auditionGain
            }
        }
        equalizerDSP.processStereo(left: left, right: right, frameCount: frameCount)
        convolutionEngine.processStereo(left: left, right: right, frameCount: frameCount)
        stereoMatrixDSP.processStereo(left: left, right: right, frameCount: frameCount)
        crossfeedDSP.processStereo(left: left, right: right, frameCount: frameCount)
        let dspActive = auditionGainActive
            || equalizerDSP.isAudioThreadActive
            || convolutionEngine.isAudioThreadActive
            || stereoMatrixDSP.isAudioThreadActive
            || crossfeedDSP.isAudioThreadActive
        replayGainProcessor.processLimiterStereo(
            left: left,
            right: right,
            frameCount: frameCount,
            dspActive: dspActive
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

/// Native iOS/iPadOS gapless audio engine backed by `AVAudioEngine` + `AVAudioSourceNode`,
/// bounded wait-free PCM ring buffer, shared `AudioDecoderFactory` (`ExtAudioFile` + `CSonoKeepCodecs`),
/// shared `EqualizerDSP` / `ReplayGainProcessor` / `CrossfeedDSP`, and full `AVAudioSession`
/// route change + interruption handling.
@MainActor
public final class MobileAudioEngine {

    // MARK: - Callbacks to MobilePlaybackController

    public var onPlaybackStateChanged: ((PlaybackStatus) -> Void)?
    public var onProgressUpdated: ((Double, Double) -> Void)?
    /// Progress ticks emitted exclusively during `privateAudition` playback so compare/ABX views
    /// can track elapsed time without touching history, scrobbling, Now Playing, or Live Activities.
    public var onPrivateAuditionProgressUpdated: ((Double, Double) -> Void)?
    public var onGaplessTrackAdvanced: ((Track, MobileEngineFormatSnapshot) -> Void)?
    public var onStreamCompleted: (() -> Void)?
    public var onSleepFadeFinished: (() -> Void)?
    public var onRouteChanged: ((AudioOutputRouteKind, String) -> Void)?
    public var onHeadphonesUnplugged: (() -> Void)?
    public var onError: ((String) -> Void)?

    // MARK: - Shared DSP Instances

    public let equalizerDSP: EqualizerDSP
    public let replayGainProcessor: ReplayGainProcessor
    public let crossfeedDSP: CrossfeedDSP
    public let stereoMatrixDSP: StereoMatrixDSP
    public let convolutionEngine: ConvolutionEngine
    private nonisolated let decodeSpeedDSP = PlaybackSpeedDSP(sampleRate: 48_000.0)
    private nonisolated let desiredPlaybackRateBits = CompatAtomicUInt64(Double(1.0).bitPattern)
    private nonisolated let desiredPreservePitch = CompatAtomicBool(true)
    private nonisolated let desiredAuditionLinearGainBits = CompatAtomicUInt64(UInt64(Float(1.0).bitPattern))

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

    /// Requests iOS `AVAudioSession.setPreferredSampleRate` to match track sample rate when
    /// connected to a USB-C DAC or wired hi-res output (default: ON).
    public var matchUSBDACSampleRate: Bool = true

    /// Plexamp-inspired Sweet Fades configuration (OFF by default; always preserves gapless albums).
    public var transitionIntelligenceSettings: TransitionIntelligenceSettings = TransitionIntelligenceSettings()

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
    private var renderContext: MobileAudioRenderContext?

    private let decodeQueue = DispatchQueue(
        label: "audio.sonokeep.ios.mobileAudioEngine.decode",
        qos: .userInitiated
    )
    private let preloadQueue = DispatchQueue(
        label: "audio.sonokeep.ios.mobileAudioEngine.preload",
        qos: .utility
    )
    private nonisolated let activeStreamBox = MobileActiveStreamBox()
    private nonisolated let decodeLoopActive = CompatAtomicBool(false)
    private nonisolated let decodeCancelGeneration = CompatAtomicUInt64(0)
    private nonisolated let decodeWakeCondition = NSCondition()
    private var currentGeneration: UInt64 = 0

    private nonisolated let pendingTransitionsBox = MobilePendingTransitionsBox()

    private nonisolated let liveRGBox = LiveReplayGainSettingsBox()
    private var pollTimer: Timer?
    private var pendingEnginePauseTask: Task<Void, Never>?
    private var isBackgroundPlaybackMode: Bool = false
    private var currentTrackDuration: Double = 0
    private var stopAtEndOfCurrentTrack: Bool = false
    private var endOfTrackFadeOutSeconds: Double = 2.0

    // AVAudioSession notifications
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var resetObserver: NSObjectProtocol?
    private var wasPlayingBeforeInterruption: Bool = false
    private let enableAudioSession: Bool

    public init(enableAudioSession: Bool = true) {
        self.enableAudioSession = enableAudioSession
        self.equalizerDSP = EqualizerDSP(sampleRate: 48_000.0)
        self.replayGainProcessor = ReplayGainProcessor(sampleRate: 48_000.0)
        self.crossfeedDSP = CrossfeedDSP(preset: .off, sampleRate: 48_000.0)
        self.stereoMatrixDSP = StereoMatrixDSP()
        self.convolutionEngine = ConvolutionEngine()
        self.liveRGBox.update(settings: replayGainSettings, isSequentialAlbumPlayback: true)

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
        pendingEnginePauseTask?.cancel()
        pollTimer?.invalidate()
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

    private func signalDecodeWake() {
        decodeWakeCondition.lock()
        decodeWakeCondition.broadcast()
        decodeWakeCondition.unlock()
    }

    // MARK: - Format Support & Refusal (10 Supported Mobile Formats; Explicit DSD & WMA Refusal)

    /// Evaluates whether a `Track` is supported on iPhone and iPad using `SupportedMobileFormats`.
    /// Explicitly refuses DSD (`.dsf`, `.dff`) and WMA (`.wma`) with a clear one-line reason.
    public nonisolated static func validateFormat(for track: Track) -> MobileFormatSupportDecision {
        let url = URL(fileURLWithPath: track.filePath)
        return validateFormat(at: url, trackFormat: track.format)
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
        auditionGainTrimDb: Double = 0.0
    ) async throws {
        let tapStart = CFAbsoluteTimeGetCurrent()
        isPrivateAuditionActive = privateAudition
        setAuditionGainTrimDb(auditionGainTrimDb)

        // 1. Validate format synchronously (refuses DSD & WMA immediately with clear one-line reason)
        let decision = Self.validateFormat(for: track)
        if case .refused(_, let reason) = decision {
            status = .stopped
            isPrivateAuditionActive = false
            setAuditionGainTrimDb(0.0)
            if !privateAudition {
                onError?(reason)
            }
            throw SonoKeepError.unsupportedFormat(reason)
        }

        guard FileManager.default.fileExists(atPath: track.filePath) else {
            let msg = "Audio file not found for \(track.displayTitle)."
            status = .stopped
            isPrivateAuditionActive = false
            setAuditionGainTrimDb(0.0)
            if !privateAudition {
                onError?(msg)
            }
            throw SonoKeepError.fileNotFound(track.filePath)
        }

        // 2. Ensure audio session is active and match USB-C DAC sample rate when requested
        let preferredTrackRate = Self.preferredPCMOutputSampleRate(for: track)
        if enableAudioSession {
            refreshCurrentRoute(notify: false)
            let shouldRequestExactRate = matchUSBDACSampleRate && (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones)
            activateAudioSessionIfNeeded(preferredSampleRate: shouldRequestExactRate ? preferredTrackRate : 48_000.0)
            refreshCurrentRoute(notify: false)
        }

        // 3. Cancel previous decode loop and bump generation
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        currentGeneration &+= 1
        let gen = currentGeneration
        decodeCancelGeneration.store(gen, ordering: .releasing)
        signalDecodeWake()

        clearPendingTransitions()
        status = .loading

        let targetOutputRate = resolvedOutputSampleRate(fallbackTrackRate: preferredTrackRate)
        try ensureAudioGraphConfigured(outputSampleRate: targetOutputRate)

        guard let ctx = renderContext else {
            throw SonoKeepError.audioEngineError("Mobile audio render context failed to initialize.")
        }
        ctx.setAuditionLinearGain(currentAuditionLinearGain)

        let xfadeEnabled = self.crossfadeEnabled
        let xfadeDuration = self.crossfadeDurationSeconds
        let stopAtEnd = self.stopAtEndOfCurrentTrack
        let endFadeSec = self.endOfTrackFadeOutSeconds
        let startOffset = max(0.0, startAtSeconds)

        // 4. Open decoder & prime first PCM burst on high-priority decode queue (< 150 ms target)
        let opened: (stream: MobileGaplessDecoderStream, format: DecodedAudioFormat, primedEOF: Bool)
        do {
            opened = try await withCheckedThrowingContinuation { continuation in
                decodeQueue.async {
                    do {
                        // Double-check real magic bytes on disk before decoding
                        let url = URL(fileURLWithPath: track.filePath)
                        let diskDecision = Self.validateFormat(at: url, trackFormat: track.format)
                        if case .refused(_, let reason) = diskDecision {
                            throw SonoKeepError.unsupportedFormat(reason)
                        }

                        let decoder = try AudioDecoderFactory.open(track: track)
                        if startOffset > 0.01 {
                            try? decoder.seek(toSeconds: startOffset)
                        }

                        let stream = MobileGaplessDecoderStream(
                            track: track,
                            decoder: decoder,
                            outputSampleRate: targetOutputRate,
                            crossfadeEnabled: xfadeEnabled,
                            crossfadeDurationSeconds: xfadeDuration
                        )
                        stream.setStopAtEndOfCurrentTrack(stopAtEnd, fadeOutSeconds: endFadeSec)

                        // Flush old audio and prime an immediate ~85 ms burst (4096 frames)
                        let originFrame = ctx.ringBuffer.flush(consumerIsStopped: !ctx.isPlayingFlag.load(ordering: .acquiring))
                        ctx.resetForNewStream(generation: gen, originRingFrame: originFrame, baseSeconds: startOffset)
                        let activeRate = Double(bitPattern: self.desiredPlaybackRateBits.load(ordering: .acquiring))
                        let activePitch = self.desiredPreservePitch.load(ordering: .acquiring)
                        ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                        self.decodeSpeedDSP.configure(rate: activeRate, preservePitch: activePitch, sampleRate: targetOutputRate)
                        self.decodeSpeedDSP.reset()

                        let primeFrames = 4096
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
                        if result.frames > 0 {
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
                        if result.reachedEOF {
                            ctx.decoderFinishedFlag.store(true, ordering: .releasing)
                        }

                        continuation.resume(returning: (stream, decoder.format, result.reachedEOF))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } catch {
            if gen == currentGeneration {
                status = .stopped
                isPrivateAuditionActive = false
                setAuditionGainTrimDb(0.0)
                if !privateAudition {
                    onError?(error.localizedDescription)
                }
            }
            throw error
        }

        // Guard against superseding play() call while opening
        guard gen == currentGeneration else {
            opened.stream.close()
            return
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
                isSequentialAlbumPlayback: isSequentialAlbumPlayback
            )
        replayGainProcessor.configure(
            computation: rg,
            preventClipping: replayGainSettings.preventClipping,
            sampleRate: targetOutputRate,
            immediate: true
        )
        equalizerDSP.sampleRate = targetOutputRate
        crossfeedDSP.sampleRate = targetOutputRate
        convolutionEngine.updateSampleRate(targetOutputRate)

        let isDSD = (track.format == .dsf || track.format == .dff)
        let dsdLabel = isDSD ? Self.dsdRateLabel(for: track) : nil
        currentFormatSnapshot = MobileEngineFormatSnapshot(
            codecName: opened.format.codecName.isEmpty ? track.format.displayName : opened.format.codecName,
            bitDepth: isDSD ? 1 : (opened.format.bitDepth > 0 ? opened.format.bitDepth : track.bitDepth),
            sampleRateHz: isDSD ? (track.sampleRate > 0 ? track.sampleRate : 2_822_400) : Int(opened.format.sampleRate.rounded()),
            channels: opened.format.channels,
            outputSampleRateHz: targetOutputRate,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: rg.isActive ? rg.appliedGainDb : nil,
            isDSDSource: isDSD,
            dsdRateLabel: dsdLabel,
            activeDSPStages: activeDSPStageLabels()
        )

        // Start audio engine immediately so tap-to-sound stays < 150 ms
        if startPaused {
            ctx.isPlayingFlag.store(false, ordering: .releasing)
            status = .paused
        } else {
            ctx.isPlayingFlag.store(true, ordering: .releasing)
            startAudioEngineIfNeeded()
            status = .playing
            startPollTimer()
        }

        lastStartLatencyMilliseconds = (CFAbsoluteTimeGetCurrent() - tapStart) * 1000.0
        if isPrivateAuditionActive {
            onPrivateAuditionProgressUpdated?(startOffset, currentTrackDuration)
        } else {
            onProgressUpdated?(startOffset, currentTrackDuration)
        }

        // Continue filling bounded ring buffer on background decode queue
        if !opened.primedEOF {
            startBackgroundDecodeLoop(generation: gen, stream: opened.stream, context: ctx)
        }

        // Preload next track AFTER first audio frames are already live (skipped during private audition)
        if !privateAudition, let nextTrack {
            preloadNextTrack(nextTrack)
        }
    }

    public func pause() {
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        guard let ctx = renderContext else {
            status = .paused
            return
        }
        ctx.isPlayingFlag.store(false, ordering: .releasing)
        stopPollTimer()
        if currentTrack != nil {
            status = .paused
        }
        // Let the click-free 12 ms mute ramp complete, then pause AVAudioEngine so the RT audio
        // thread stops waking 100x/sec while paused and locked.
        pendingEnginePauseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled, let self, self.status != .playing else { return }
            self.audioEngine?.pause()
        }
    }

    public func resume() {
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        guard let ctx = renderContext, currentTrack != nil else { return }
        if enableAudioSession {
            activateAudioSessionIfNeeded(preferredSampleRate: configuredOutputSampleRate)
        }
        ctx.cancelSleepFade()
        ctx.isPlayingFlag.store(true, ordering: .releasing)
        startAudioEngineIfNeeded()
        status = .playing
        startPollTimer()
        signalDecodeWake()
    }

    public func stop() {
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        currentGeneration &+= 1
        decodeCancelGeneration.store(currentGeneration, ordering: .releasing)
        signalDecodeWake()
        stopPollTimer()

        renderContext?.isPlayingFlag.store(false, ordering: .releasing)
        renderContext?.cancelSleepFade()
        _ = renderContext?.ringBuffer.requestFlush()

        audioEngine?.pause()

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
    }

    public func seek(to seconds: Double) {
        telemetryTap.requestFlush()
        guard let ctx = renderContext, currentTrack != nil else { return }
        let target = max(0.0, min(currentTrackDuration > 0 ? currentTrackDuration : seconds, seconds))
        // Bump generation so any active decode loop exits immediately before seeking
        pendingEnginePauseTask?.cancel()
        pendingEnginePauseTask = nil
        currentGeneration &+= 1
        let gen = currentGeneration

        guard let stream = activeStreamBox.current() else { return }

        let wasPlaying = (status == .playing)
        decodeCancelGeneration.store(gen, ordering: .releasing)
        signalDecodeWake()
        ctx.isPlayingFlag.store(false, ordering: .releasing)
        clearPendingTransitions()

        decodeQueue.async { [weak self] in
            guard let self else { return }
            do {
                try stream.seekPrimary(toSeconds: target)
                let origin = ctx.ringBuffer.flush(consumerIsStopped: !wasPlaying)
                ctx.resetForNewStream(generation: gen, originRingFrame: origin, baseSeconds: target)
                let activeRate = Double(bitPattern: self.desiredPlaybackRateBits.load(ordering: .acquiring))
                let activePitch = self.desiredPreservePitch.load(ordering: .acquiring)
                ctx.playbackRateBits.store(max(0.5, min(2.0, activeRate)).bitPattern, ordering: .releasing)
                self.decodeSpeedDSP.configure(rate: activeRate, preservePitch: activePitch, sampleRate: ctx.outputSampleRate)
                self.decodeSpeedDSP.reset()

                // Prime immediate post-seek chunk
                let primeFrames = 2048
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
                if res.frames > 0 {
                    _ = pL.withUnsafeBufferPointer { lPtr in
                        pR.withUnsafeBufferPointer { rPtr in
                            ctx.ringBuffer.write(
                                left: lPtr.baseAddress!,
                                right: rPtr.baseAddress!,
                                frameCount: res.frames
                            )
                        }
                    }
                }
                if res.reachedEOF {
                    ctx.decoderFinishedFlag.store(true, ordering: .releasing)
                }

                Task { @MainActor in
                    guard gen == self.currentGeneration else { return }
                    if wasPlaying {
                        ctx.isPlayingFlag.store(true, ordering: .releasing)
                        self.startAudioEngineIfNeeded()
                    }
                    if self.isPrivateAuditionActive {
                        self.onPrivateAuditionProgressUpdated?(target, self.currentTrackDuration)
                    } else {
                        self.onProgressUpdated?(target, self.currentTrackDuration)
                    }
                    if !res.reachedEOF {
                        self.startBackgroundDecodeLoop(generation: gen, stream: stream, context: ctx)
                    }
                }
            } catch {
                Task { @MainActor in
                    self.onError?(error.localizedDescription)
                }
            }
        }
    }

    /// Pre-opens `track` on the dedicated background preload queue so the active stream
    /// transitions gaplessly without ever contending with the active PCM decode loop.
    public func preloadNextTrack(_ track: Track?) {
        guard let stream = activeStreamBox.current() else { return }

        if isPrivateAuditionActive {
            preloadQueue.async {
                stream.clearPreloadedNext()
            }
            return
        }

        guard let track else {
            preloadQueue.async {
                stream.clearPreloadedNext()
            }
            return
        }

        // Refuse unsupported next tracks cleanly without aborting current track playback
        guard Self.validateFormat(for: track).isSupported else {
            preloadQueue.async {
                stream.clearPreloadedNext()
            }
            return
        }

        let gen = currentGeneration
        let cancelGen = decodeCancelGeneration
        let currentTrackForTransition = self.currentTrack
        let transitionConfig = self.transitionIntelligenceSettings
        let fallbackCrossfadeEnabled = self.crossfadeEnabled
        let fallbackCrossfadeSeconds = self.crossfadeDurationSeconds
        preloadQueue.async {
            guard cancelGen.load(ordering: .acquiring) == gen else { return }
            let url = URL(fileURLWithPath: track.filePath)
            guard Self.validateFormat(at: url, trackFormat: track.format).isSupported else {
                stream.clearPreloadedNext()
                return
            }
            do {
                let nextDec = try AudioDecoderFactory.open(track: track)
                guard cancelGen.load(ordering: .acquiring) == gen else {
                    nextDec.close()
                    return
                }
                if transitionConfig.sweetFadesEnabled, let current = currentTrackForTransition {
                    let fromEnv = try? TransitionIntelligence.analyzeEnvelope(
                        at: URL(fileURLWithPath: current.filePath),
                        silenceThresholdDb: transitionConfig.silenceThresholdDb
                    )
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
                    stream.updateCrossfade(enabled: plan.shouldCrossfade, durationSeconds: plan.overlapSeconds)
                } else {
                    stream.updateCrossfade(enabled: fallbackCrossfadeEnabled, durationSeconds: fallbackCrossfadeSeconds)
                }
                stream.setPreloadedNext(track: track, decoder: nextDec)
            } catch {
                stream.clearPreloadedNext()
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
        refreshFormatSnapshotDSPStages()
    }

    /// Loads an impulse response file (`.wav`, `.aiff`, `.caf`) off the audio thread and swaps cleanly.
    public func loadImpulseResponse(at url: URL) throws -> LoadedImpulseInfo {
        convolutionEngine.updateSampleRate(configuredOutputSampleRate)
        let info = try convolutionEngine.loadImpulseFile(at: url)
        refreshFormatSnapshotDSPStages()
        return info
    }

    public func clearImpulseResponse() {
        convolutionEngine.clearImpulse()
        refreshFormatSnapshotDSPStages()
    }

    /// Updates playback speed (`0.5x...2.0x`) and pitch-preservation mode (WSOLA vs varispeed).
    public func setPlaybackRate(_ rate: Double, preservePitch: Bool? = nil) {
        let clamped = max(0.5, min(2.0, rate))
        let nextPitch = preservePitch ?? self.preservePitch
        let changed = abs(clamped - self.playbackRate) > 0.001 || nextPitch != self.preservePitch
        self.playbackRate = clamped
        self.preservePitch = nextPitch
        desiredPlaybackRateBits.store(clamped.bitPattern, ordering: .releasing)
        desiredPreservePitch.store(nextPitch, ordering: .releasing)
        renderContext?.playbackRateBits.store(clamped.bitPattern, ordering: .releasing)
        refreshFormatSnapshotDSPStages()

        if changed, currentTrack != nil {
            seek(to: currentPlaybackTimeSeconds)
        }
    }

    /// Returns human-readable labels for every active DSP stage in the mobile signal path.
    public func activeDSPStageLabels() -> [String] {
        var labels: [String] = []
        if currentFormatSnapshot.replayGainDB != nil {
            labels.append("ReplayGain")
        }
        if abs(auditionGainTrimDb) >= 0.005 {
            labels.append(String(format: "Audition Trim %+.2f dB", auditionGainTrimDb))
        }
        if equalizerDSP.isEffectivelyActive {
            labels.append("Equalizer")
        }
        if convolutionEngine.isAudioThreadActive || convolutionEngine.currentSettings.isEffectivelyActive {
            labels.append("Convolution (\(convolutionEngine.currentSettings.effectiveDisplayName))")
        }
        if stereoMatrixDSP.currentSettings.isEffectivelyActive {
            labels.append("Stereo Matrix (\(stereoMatrixDSP.currentSettings.activeSummary))")
        }
        if crossfeedDSP.isActive {
            labels.append("Crossfeed")
        }
        if abs(playbackRate - 1.0) > 0.005 {
            labels.append(String(format: "Speed %.2gx", playbackRate))
        }
        return labels
    }

    private func refreshFormatSnapshotDSPStages() {
        currentFormatSnapshot = MobileEngineFormatSnapshot(
            codecName: currentFormatSnapshot.codecName,
            bitDepth: currentFormatSnapshot.bitDepth,
            sampleRateHz: currentFormatSnapshot.sampleRateHz,
            channels: currentFormatSnapshot.channels,
            outputSampleRateHz: configuredOutputSampleRate,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: currentFormatSnapshot.replayGainDB,
            isDSDSource: currentFormatSnapshot.isDSDSource,
            dsdRateLabel: currentFormatSnapshot.dsdRateLabel,
            activeDSPStages: activeDSPStageLabels()
        )
    }

    private static func preferredPCMOutputSampleRate(for track: Track) -> Double {
        if track.format == .dsf || track.format == .dff {
            if track.sampleRate >= 5_644_800 {
                return 176_400.0
            }
            return 88_200.0
        }
        return track.sampleRate >= 8_000 ? Double(track.sampleRate) : 48_000.0
    }

    private nonisolated static func dsdRateLabel(for track: Track) -> String {
        let rate = track.sampleRate
        if rate >= 11_289_600 { return "DSD256" }
        if rate >= 5_644_800 { return "DSD128" }
        return "DSD64"
    }

    /// Configures whether playback stops cleanly (with gentle fade out) at the end of the current song.
    public func setStopAtEndOfCurrentTrack(_ stop: Bool, fadeOutSeconds: Double = 2.0) {
        stopAtEndOfCurrentTrack = stop
        endOfTrackFadeOutSeconds = max(0.0, min(8.0, fadeOutSeconds))
        activeStreamBox.current()?.setStopAtEndOfCurrentTrack(stop, fadeOutSeconds: endOfTrackFadeOutSeconds)
    }

    /// Starts a smooth fade-out directly on the real-time audio thread for countdown sleep timers.
    public func beginSleepFadeOut(durationSeconds: Double = 5.0) {
        renderContext?.beginSleepFade(durationSeconds: durationSeconds)
    }

    public func cancelSleepFadeOut() {
        renderContext?.cancelSleepFade()
        setStopAtEndOfCurrentTrack(false)
    }

    /// Current playback elapsed position in seconds from the real-time render frame counter.
    public var currentPlaybackTimeSeconds: Double {
        renderContext?.currentPlaybackSeconds() ?? 0.0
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
        convolutionEngine.processStereo(left: left, right: right, frameCount: frameCount)
        stereoMatrixDSP.processStereo(left: left, right: right, frameCount: frameCount)
        crossfeedDSP.processStereo(left: left, right: right, frameCount: frameCount)
        let dspActive = auditionGainActive
            || equalizerDSP.isEffectivelyActive
            || convolutionEngine.isAudioThreadActive
            || stereoMatrixDSP.isAudioThreadActive
            || crossfeedDSP.isActive
        replayGainProcessor.processLimiterStereo(
            left: left,
            right: right,
            frameCount: frameCount,
            dspActive: dspActive
        )
    }

    // MARK: - Private Background Decode Pump

    private func startBackgroundDecodeLoop(
        generation: UInt64,
        stream: MobileGaplessDecoderStream,
        context: MobileAudioRenderContext
    ) {
        let loopActive = decodeLoopActive
        let cancelGen = decodeCancelGeneration
        let wakeCondition = decodeWakeCondition
        let rgBox = liveRGBox
        let transitionsBox = pendingTransitionsBox
        let speedDSP = decodeSpeedDSP
        let speedRateBits = desiredPlaybackRateBits
        let speedPitchFlag = desiredPreservePitch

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
                let free = context.ringBuffer.availableToWrite
                if free < lowWatermarkFree {
                    // Ring buffer is comfortably filled (>66% of 2.5s); wait on condition variable so
                    // cancel/seek wakes in 0 ms while steady-state playback uses <=5 wakeups/sec instead of 67/sec.
                    let waitInterval = context.isPlayingFlag.load(ordering: .acquiring) ? 0.20 : 0.40
                    wakeCondition.lock()
                    if cancelGen.load(ordering: .acquiring) == generation {
                        _ = wakeCondition.wait(until: Date().addingTimeInterval(waitInterval))
                    }
                    wakeCondition.unlock()
                    continue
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

                    // Enqueue any sample-accurate gapless/crossfade segment markers BEFORE writing frames
                    if !result.transitions.isEmpty {
                        let (rgSettings, isSeqAlbum) = rgBox.snapshot()
                        for transition in result.transitions {
                            let rg = ReplayGainProcessor.compute(
                                track: transition.nextTrack,
                                settings: rgSettings,
                                isSequentialAlbumPlayback: isSeqAlbum
                            )
                            let snapshot = MobileEngineFormatSnapshot(
                                codecName: transition.nextFormat.codecName.isEmpty
                                    ? transition.nextTrack.format.displayName
                                    : transition.nextFormat.codecName,
                                bitDepth: transition.nextFormat.bitDepth > 0
                                    ? transition.nextFormat.bitDepth
                                    : transition.nextTrack.bitDepth,
                                sampleRateHz: Int(transition.nextFormat.sampleRate.rounded()),
                                channels: transition.nextFormat.channels,
                                outputSampleRateHz: outRate,
                                replayGainDB: rg.isActive ? rg.appliedGainDb : nil
                            )
                            let markerID = transitionsBox.register(
                                track: transition.nextTrack,
                                format: snapshot
                            )
                            let boundaryFrame = writeOriginFrame &+ UInt64(transition.frameOffsetInBlock)
                            let marker = MobileGaplessSegmentMarker(
                                ringFrame: boundaryFrame,
                                markerID: markerID,
                                generation: generation,
                                trackStartSeconds: 0.0,
                                replayGainLinear: rg.isActive ? rg.linearGain : 1.0,
                                replayGainBypassed: !rg.isActive,
                                preventClipping: rgSettings.preventClipping,
                                sampleRate: outRate,
                                wasCrossfaded: transition.wasCrossfaded
                            )
                            _ = context.segmentQueue.push(marker)
                        }
                    }

                    if result.frames > 0 {
                        let currentRate = Double(bitPattern: speedRateBits.load(ordering: .acquiring))
                        let currentPitch = speedPitchFlag.load(ordering: .acquiring)
                        if abs(currentRate - speedDSP.currentRate) > 0.001 || currentPitch != speedDSP.isPitchPreserved {
                            speedDSP.configure(rate: currentRate, preservePitch: currentPitch, sampleRate: outRate)
                        }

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
                        context.decoderFinishedFlag.store(true, ordering: .releasing)
                        break
                    }
                } catch {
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
        if let engine = audioEngine,
           renderContext != nil,
           abs(configuredOutputSampleRate - clampedRate) < 1.0 {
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
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: capacity)
        let ctx = MobileAudioRenderContext(
            ringBuffer: ring,
            equalizerDSP: equalizerDSP,
            replayGainProcessor: replayGainProcessor,
            crossfeedDSP: crossfeedDSP,
            stereoMatrixDSP: stereoMatrixDSP,
            convolutionEngine: convolutionEngine,
            outputSampleRate: clampedRate,
            playbackRate: playbackRate,
            auditionLinearGain: currentAuditionLinearGain
        )
        self.renderContext = ctx
        self.configuredOutputSampleRate = clampedRate

        guard let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: clampedRate,
            channels: 2,
            interleaved: false
        ) else {
            throw SonoKeepError.audioEngineError("Unable to create stereo Float32 AVAudioFormat at \(clampedRate) Hz.")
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
            ctx.render(left: leftPtr, right: rightPtr, frameCount: count)
            if meter.isObserverActive {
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

    private func startAudioEngineIfNeeded() {
        guard let engine = audioEngine else { return }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                // In headless Simulator environments without audio hardware, keep logical playback non-crashing
                // while surfacing real errors on physical devices.
                #if !targetEnvironment(simulator)
                onError?("Unable to start audio output: \(error.localizedDescription)")
                #endif
            }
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
        try? session.setActive(true)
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
    }

    /// Processes an `AVAudioSession.routeChangeNotification` (also callable directly from unit tests).
    public func handleRouteChangeNotification(reasonRaw: UInt?) {
        if let reasonRaw,
           let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
           reason == .oldDeviceUnavailable {
            // Pause cleanly on headphone unplug or Bluetooth disconnect
            if status == .playing {
                pause()
            }
            onHeadphonesUnplugged?()
        }
        refreshCurrentRoute(notify: true)

        // If a USB-C DAC or wired device changed the hardware sample rate, reconfigure DSP & graph cleanly.
        if enableAudioSession {
            if matchUSBDACSampleRate,
               (currentRouteKind == .usbDAC || currentRouteKind == .wiredHeadphones),
               let track = currentTrack {
                let desired = Self.preferredPCMOutputSampleRate(for: track)
                try? AVAudioSession.sharedInstance().setPreferredSampleRate(desired)
            }
            let sessionRate = AVAudioSession.sharedInstance().sampleRate
            if sessionRate >= 8_000.0 && abs(sessionRate - configuredOutputSampleRate) >= 1.0 {
                reconfigureForHardwareSampleRateChange(newSampleRate: sessionRate)
            } else {
                refreshFormatSnapshotDSPStages()
            }
        }
    }

    /// Reconfigures DSP sample rates and rebuilds the audio graph cleanly when hardware output rate changes
    /// (for example when plugging in a 96 kHz or 192 kHz USB-C DAC mid-playback).
    public func reconfigureForHardwareSampleRateChange(newSampleRate: Double) {
        let clamped = max(8_000.0, newSampleRate)
        equalizerDSP.sampleRate = clamped
        crossfeedDSP.sampleRate = clamped
        convolutionEngine.updateSampleRate(clamped)

        guard abs(clamped - configuredOutputSampleRate) >= 1.0 else {
            refreshFormatSnapshotDSPStages()
            return
        }

        guard let track = currentTrack else {
            configuredOutputSampleRate = clamped
            refreshFormatSnapshotDSPStages()
            return
        }

        let wasPlaying = (status == .playing)
        let savedTime = currentPlaybackTimeSeconds
        let preloaded = activeStreamBox.current()?.preloadedNextTrack
        let wasPrivate = isPrivateAuditionActive
        let savedTrimDb = auditionGainTrimDb
        Task { @MainActor [weak self] in
            guard let self, self.currentTrack?.id == track.id else { return }
            try? await self.play(
                track: track,
                nextTrack: wasPrivate ? nil : preloaded,
                startAtSeconds: savedTime,
                startPaused: !wasPlaying,
                privateAudition: wasPrivate,
                auditionGainTrimDb: savedTrimDb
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
            wasPlayingBeforeInterruption = (status == .playing)
            if wasPlayingBeforeInterruption {
                pause()
            }
        case .ended:
            let options = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            if wasPlayingBeforeInterruption && options.contains(.shouldResume) {
                wasPlayingBeforeInterruption = false
                resume()
            } else {
                wasPlayingBeforeInterruption = false
            }
        @unknown default:
            break
        }
    }

    private func handleMediaServicesReset() {
        let wasPlaying = (status == .playing)
        let savedTrack = currentTrack
        let savedTime = currentPlaybackTimeSeconds
        let wasPrivate = isPrivateAuditionActive
        let savedTrimDb = auditionGainTrimDb
        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        renderContext = nil
        configureAudioSessionIfNeeded()
        refreshCurrentRoute(notify: true)
        if let track = savedTrack {
            Task { @MainActor in
                try? await self.play(
                    track: track,
                    startAtSeconds: savedTime,
                    startPaused: !wasPlaying,
                    privateAudition: wasPrivate,
                    auditionGainTrimDb: savedTrimDb
                )
            }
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

    private func drainRenderEventsAndUpdateProgress() {
        guard let ctx = renderContext else { return }

        while let event = ctx.eventQueue.pop() {
            guard event.generation == currentGeneration else { continue }
            switch event.kind {
            case .none:
                break
            case .segmentAdvanced:
                if let info = consumePendingTransition(markerID: event.markerID) {
                    currentTrack = info.track
                    currentFormatSnapshot = info.format
                    let dur = activeStreamBox.current()?.currentTrackDurationSeconds ?? info.track.effectiveDurationSeconds
                    currentTrackDuration = dur > 0 ? dur : info.track.effectiveDurationSeconds
                    if !isPrivateAuditionActive {
                        onGaplessTrackAdvanced?(info.track, info.format)
                    }
                }
            case .streamCompleted:
                stopPollTimer()
                status = .stopped
                if !isPrivateAuditionActive {
                    onStreamCompleted?()
                }
                return
            case .sleepFadeFinished:
                stopPollTimer()
                status = .paused
                onSleepFadeFinished?()
                return
            }
        }

        if status == .playing {
            let elapsed = ctx.currentPlaybackSeconds()
            // Guard against missed/dropped completion events or resuming an already-drained stream
            let decoderDone = ctx.decoderFinishedFlag.load(ordering: .acquiring)
            let ringDrained = ctx.ringBuffer.availableToRead == 0
            let renderHalted = !ctx.isPlayingFlag.load(ordering: .acquiring)
            if decoderDone && ringDrained && (renderHalted || (currentTrackDuration > 0 && elapsed >= currentTrackDuration - 0.02)) {
                stopPollTimer()
                status = .stopped
                if !isPrivateAuditionActive {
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
        activeStreamBox.current()?.updateCrossfade(enabled: crossfadeEnabled, durationSeconds: crossfadeDurationSeconds)
    }

    private func reapplyCurrentTrackReplayGain() {
        guard !isPrivateAuditionActive, let track = currentTrack else { return }
        let rg = ReplayGainProcessor.compute(
            track: track,
            settings: replayGainSettings,
            isSequentialAlbumPlayback: isSequentialAlbumPlayback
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
            channels: currentFormatSnapshot.channels,
            outputSampleRateHz: currentFormatSnapshot.outputSampleRateHz,
            audioSessionSampleRateHz: audioSessionReportedSampleRateHz,
            replayGainDB: rg.isActive ? rg.appliedGainDb : nil,
            isDSDSource: currentFormatSnapshot.isDSDSource,
            dsdRateLabel: currentFormatSnapshot.dsdRateLabel,
            activeDSPStages: activeDSPStageLabels()
        )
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
