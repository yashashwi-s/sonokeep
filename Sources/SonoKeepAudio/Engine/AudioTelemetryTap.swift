import Accelerate
import Foundation
import SonoKeepCore

/// Spectra, legacy levels and calibrated instruments travel together on the same clock.
public typealias AudioTelemetrySnapshot = AudioTelemetryFrame
public typealias AudioMeterSnapshot = AudioTelemetryFrame

/// Snapshot produced off-thread for Theater Mode (48 bands + stereo RMS/peak dBFS) and Dock Mini-Spectrum (24 bands).
public struct AudioTelemetryFrame: Sendable, Hashable {
    /// 48 logarithmic magnitude bands normalized to `0.0...1.0` (mapped from -72 dBFS...0 dBFS).
    public var spectrum48: [Float]
    /// 24 downsampled logarithmic bands for the compact Dock Mini-Spectrum (`0.0...1.0`).
    public var spectrum24: [Float]
    /// Left / right integrated RMS level in dBFS (`-96...0`). Reference: `0 VU = -18 dBFS`.
    public var leftRMSdBFS: Float
    public var rightRMSdBFS: Float
    /// Highest recent RMS level in dBFS (`-96...0`), held and then falling. Not a sample peak: a sine reads 3 dB lower here.
    public var leftPeakHolddBFS: Float
    public var rightPeakHolddBFS: Float
    /// Active sample rate of the observed PCM stream (Hz).
    public var sampleRate: Double
    /// False when DoP, encoded passthrough, or unsupported exclusive output prevents PCM observation.
    public var isAvailable: Bool
    /// Human-readable reason when `isAvailable == false`.
    public var unavailableReason: String?

    /// Ballistic readings in VU. -120 denotes rest. Only the dial, not the data, stops at +3.
    public var leftVU: Float = -120
    public var rightVU: Float = -120
    public var leftSamplePeakDB: Float = -60
    public var rightSamplePeakDB: Float = -60
    public var leftHeldSamplePeakDB: Float = -60
    public var rightHeldSamplePeakDB: Float = -60
    public var leftOverload = false
    public var rightOverload = false

    /// Smoothed Pearson phase correlation, `-1...1`: `+1` mono, `-1` polarity-inverted, `0` on silence.
    public var phaseCorrelation: Float = 0
    /// Normalised RMS balance `(R - L) / (R + L)`, `-1...1`. Negative leans left. `0` on silence.
    public var stereoBalance: Float = 0
    /// Up to 64 goniometer points from the latest analysis block, oldest first.
    /// 45° rotation: `x = (L - R) / √2` (side), `y = (L + R) / √2` (mid), both clamped to `-1...1`.
    public var goniometerPoints: [StereoVectorPoint] = []

    /// ITU-R BS.1770-4 / EBU R128 Momentary (400 ms), Short-Term (3 s), Integrated loudness (LUFS) & LRA (LU).
    public var momentaryLUFS: Float = -70
    public var shortTermLUFS: Float = -70
    public var integratedLUFS: Float = -70
    public var loudnessRangeLU: Float = 0
    /// 4× oversampled inter-sample True Peak level in dBTP (`-96...`).
    public var truePeakLeftDBTP: Float = -96
    public var truePeakRightDBTP: Float = -96

    /// The held sample peak for a meter that goes lower than the -60 dBFS where the sample peak scale ends.
    public var leftLinkPeakDBFS: Float { leftHeldSamplePeakDB > -60 ? leftHeldSamplePeakDB : min(-60, leftPeakHolddBFS) }
    public var rightLinkPeakDBFS: Float { rightHeldSamplePeakDB > -60 ? rightHeldSamplePeakDB : min(-60, rightPeakHolddBFS) }

    /// Amplitude-proportional needle position in degrees relative to vertical.
    public static func vuDeflectionAngle(vu: Float) -> Double {
        guard vu > -120 else { return -50 }
        return -50 + 100 * min(1, pow(10, (Double(vu) - 3) / 20))
    }

    mutating func clearPeaks() {
        leftSamplePeakDB = -60
        rightSamplePeakDB = -60
        leftHeldSamplePeakDB = -60
        rightHeldSamplePeakDB = -60
        leftOverload = false
        rightOverload = false
        truePeakLeftDBTP = -96
        truePeakRightDBTP = -96
    }

    public static let silent = AudioTelemetryFrame(
        spectrum48: Array(repeating: 0, count: 48),
        spectrum24: Array(repeating: 0, count: 24),
        leftRMSdBFS: -96,
        rightRMSdBFS: -96,
        leftPeakHolddBFS: -96,
        rightPeakHolddBFS: -96,
        sampleRate: 44_100,
        isAvailable: true,
        unavailableReason: nil
    )

    public static func unavailable(reason: String) -> AudioTelemetryFrame {
        AudioTelemetryFrame(
            spectrum48: Array(repeating: 0, count: 48),
            spectrum24: Array(repeating: 0, count: 24),
            leftRMSdBFS: -96,
            rightRMSdBFS: -96,
            leftPeakHolddBFS: -96,
            rightPeakHolddBFS: -96,
            sampleRate: 44_100,
            isAvailable: false,
            unavailableReason: reason
        )
    }

    public init(
        spectrum48: [Float],
        spectrum24: [Float],
        leftRMSdBFS: Float,
        rightRMSdBFS: Float,
        leftPeakHolddBFS: Float,
        rightPeakHolddBFS: Float,
        sampleRate: Double,
        isAvailable: Bool,
        unavailableReason: String?
    ) {
        self.spectrum48 = spectrum48
        self.spectrum24 = spectrum24
        self.leftRMSdBFS = leftRMSdBFS
        self.rightRMSdBFS = rightRMSdBFS
        self.leftPeakHolddBFS = leftPeakHolddBFS
        self.rightPeakHolddBFS = rightPeakHolddBFS
        self.sampleRate = sampleRate
        self.isAvailable = isAvailable
        self.unavailableReason = unavailableReason
    }

    /// Calibrated VU deflection (`0 VU = -18 dBFS`), clamped to `-20...+3 VU` normalized `0...1`.
    public static func vuNormalized(fromRMSdBFS dBFS: Float) -> Float {
        let vu = dBFS + 18.0
        return min(max((vu + 20.0) / 23.0, 0.0), 1.0)
    }
}

/// Real-time-safe, wait-free SPSC stereo PCM tap and off-thread vDSP FFT/VU analyzer.
///
/// Audio-thread guarantees (`pushAudioThread`):
/// - Zero heap allocations, zero locks, zero Swift ARC retains, zero logging, zero FFT work.
/// - Single relaxed atomic check (`isObserverActive`) short-circuits immediately when meters are hidden.
/// - Drops analysis frames silently on ring overflow; never contends with playback buffers.
/// - Never inspects or converts DoP / encoded passthrough streams.
public final class AudioTelemetryTap: @unchecked Sendable {
    /// Transform length at 44.1 and 48 kHz. Higher rates use a longer one, so the bass is resolved equally well at all of them.
    public static let fftSize = 4096
    static func fftSize(for sampleRate: Double) -> Int {
        var size = fftSize
        while size < 32_768, sampleRate > 50_000 * Double(size / fftSize) { size *= 2 }
        return size
    }
    public static let ringCapacityFrames = 65536 // Power of two (170 ms at 384 kHz)
    private static let ringMask = UInt64(ringCapacityFrames - 1)

    // Pre-allocated once at init; zero RT heap allocations.
    private let leftRing: UnsafeMutablePointer<Float>
    private let rightRing: UnsafeMutablePointer<Float>

    // Wait-free SPSC indices & flags
    private let writeIndex = CompatAtomicUInt64(0)
    private let readIndex = CompatAtomicUInt64(0)
    private let observerCount = CompatAtomicUInt32(0)
    private let sampleRateBits = CompatAtomicUInt64(Double(44_100.0).bitPattern)
    private let isDoPActive = CompatAtomicBool(false)
    private let flushRequested = CompatAtomicBool(false)
    private let flushBoundary = CompatAtomicUInt64(0)
    private let programmeResetRequested = CompatAtomicBool(false)
    private let programmeBoundary = CompatAtomicUInt64(0)

    // Off-RT analyzer state (accessed only on analyzerLock / consumer thread)
    private let analyzerLock = NSLock()
    private var meter = AudioMeterDetector()
    private var loudness = BroadcastLoudnessDetector()
    private var sharedDistributor: AudioTelemetryDistributor?
    private var distributedFrame: AudioTelemetryFrame?
    private var fftSetup: FFTSetup?
    private var hannWindow: [Float] = []
    private var windowedLeft: [Float] = []
    private var windowedRight: [Float] = []
    private var bandSpectrum = BandSpectrum()
    private var rollingLeft: [Float] = []
    private var rollingRight: [Float] = []
    private var rollingFilled: Int = 0
    private var smoothedRMSL: Float = 0
    private var smoothedRMSR: Float = 0
    private var peakHoldL: Float = -96
    private var peakHoldR: Float = -96
    private var peakHoldCounterL: Int = 0
    private var peakHoldCounterR: Int = 0
    private var smoothedBands48: [Float] = Array(repeating: 0, count: 48)

    public init() {
        leftRing = UnsafeMutablePointer<Float>.allocate(capacity: Self.ringCapacityFrames)
        rightRing = UnsafeMutablePointer<Float>.allocate(capacity: Self.ringCapacityFrames)
        leftRing.initialize(repeating: 0, count: Self.ringCapacityFrames)
        rightRing.initialize(repeating: 0, count: Self.ringCapacityFrames)

        useTransform(of: Self.fftSize)
    }

    /// Sets up the transform and starts it with an empty window. Never called on the audio thread.
    private func useTransform(of n: Int) {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
        fftSetup = vDSP_create_fftsetup(vDSP_Length(n.trailingZeroBitCount), FFTRadix(kFFTRadix2))
        hannWindow = [Float](repeating: 0, count: n)
        vDSP_hann_window(&hannWindow, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
        windowedLeft = [Float](repeating: 0, count: n)
        windowedRight = windowedLeft
        rollingLeft = windowedLeft
        rollingRight = windowedLeft
        rollingFilled = 0
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
        leftRing.deallocate()
        rightRing.deallocate()
    }

    /// True if at least one visible meter (Theater Mode or Mini-Spectrum) is subscribed.
    @inline(__always)
    public var isObserverActive: Bool {
        observerCount.load(ordering: .relaxed) > 0
    }

    /// All visible meters and spectra on this engine share one ring consumer.
    public var distributor: AudioTelemetryDistributor {
        analyzerLock.withLock {
            if let sharedDistributor { return sharedDistributor }
            let created = AudioTelemetryDistributor(tap: self)
            sharedDistributor = created
            return created
        }
    }

    /// Music has arrived since the last look.
    var hasUnreadSound: Bool { writeIndex.load(ordering: .acquiring) != readIndex.load(ordering: .relaxed) }

    func beginDistribution() {
        analyzerLock.withLock {
            distributedFrame = .silent
            let count = observerCount.load(ordering: .acquiring)
            observerCount.store(count &+ 1, ordering: .releasing)
        }
    }

    func endDistribution() {
        analyzerLock.withLock {
            distributedFrame = nil
            unregisterLocked()
        }
    }

    public func resetPeaks() {
        analyzerLock.withLock {
            meter.resetPeaks()
            loudness.resetTruePeaks()
            distributedFrame?.clearPeaks()
        }
    }

    /// Resets integrated loudness, LRA, momentary/short-term readouts, and true-peak holds.
    public func resetLoudness() {
        analyzerLock.withLock {
            loudness.reset()
            distributedFrame?.momentaryLUFS = -70
            distributedFrame?.shortTermLUFS = -70
            distributedFrame?.integratedLUFS = -70
            distributedFrame?.loudnessRangeLU = 0
            distributedFrame?.truePeakLeftDBTP = -96
            distributedFrame?.truePeakRightDBTP = -96
        }
    }

    /// Resets all off-RT meter, spectrum, and loudness state and flushes queued PCM.
    public func reset() {
        requestFlush()
        analyzerLock.withLock {
            meter = AudioMeterDetector()
            loudness.reset()
            if distributedFrame != nil {
                distributedFrame = .silent
            }
        }
    }

    /// Updates DoP passthrough exclusion mode off-RT, resetting loudness state when entering DoP.
    public func setDoPMode(_ enabled: Bool) {
        if enabled {
            requestFlush()
            isDoPActive.store(true, ordering: .releasing)
            analyzerLock.withLock {
                loudness.reset()
                if distributedFrame != nil {
                    distributedFrame = .unavailable(reason: String(localized: "Meters unavailable for DoP DSD output"))
                }
            }
        } else {
            isDoPActive.store(false, ordering: .releasing)
        }
    }

    public func registerObserver() {
        analyzerLock.lock()
        let current = observerCount.load(ordering: .acquiring)
        observerCount.store(current &+ 1, ordering: .releasing)
        analyzerLock.unlock()
    }

    public func unregisterObserver() {
        analyzerLock.withLock { unregisterLocked() }
    }

    private func unregisterLocked() {
        let current = observerCount.load(ordering: .acquiring)
        if current > 0 {
            observerCount.store(current &- 1, ordering: .releasing)
            if current == 1 { requestFlush() }
        }
    }

    /// Requests stale analysis frame flush on seek, sample-rate change, or track replacement.
    public func requestFlush() {
        flushBoundary.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
        flushRequested.store(true, ordering: .releasing)
    }

    /// Starts a new loudness, range and peak measurement at the current write position. Wait-free, so the audio
    /// thread can call it at a gapless track boundary. Spectrum and needle ballistics carry straight on.
    public func requestProgrammeReset() {
        programmeBoundary.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
        programmeResetRequested.store(true, ordering: .releasing)
    }

    /// Real-time audio-thread push. Zero locks, zero allocations, zero waits.
    /// Drops overflow frames silently so playback is never affected.
    @inline(__always)
    public func pushAudioThread(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Double,
        isDoP: Bool
    ) {
        if isDoP {
            if !isDoPActive.load(ordering: .relaxed) {
                requestFlush()
                isDoPActive.store(true, ordering: .releasing)
            }
            return
        }
        if isDoPActive.load(ordering: .relaxed) {
            isDoPActive.store(false, ordering: .relaxed)
        }
        guard frameCount > 0, observerCount.load(ordering: .relaxed) > 0 else { return }

        if sampleRate > 0 {
            sampleRateBits.store(sampleRate.bitPattern, ordering: .relaxed)
        }

        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let used = Int(w &- r)
        let free = Self.ringCapacityFrames - used
        guard free > 0 else { return } // Drop silently on overflow

        let toWrite = min(frameCount, free)
        let startIdx = Int(w & Self.ringMask)
        let firstChunk = min(toWrite, Self.ringCapacityFrames - startIdx)
        leftRing.advanced(by: startIdx).update(from: left, count: firstChunk)
        rightRing.advanced(by: startIdx).update(from: right, count: firstChunk)

        let secondChunk = toWrite - firstChunk
        if secondChunk > 0 {
            leftRing.update(from: left.advanced(by: firstChunk), count: secondChunk)
            rightRing.update(from: right.advanced(by: firstChunk), count: secondChunk)
        }

        writeIndex.store(w &+ UInt64(toWrite), ordering: .releasing)
    }

    /// Consumes queued PCM on a background/UI timer thread and returns a calibrated `AudioTelemetryFrame`.
    /// Call at up to 30 Hz (Theater) or 15 Hz (Dock).
    public func pollFrame(isPlaying: Bool) -> AudioTelemetryFrame {
        analyzerLock.withLock {
            // A legacy spectrum may still be polling alongside a subscribed G5 meter.
            if isDoPActive.load(ordering: .acquiring) {
                loudness.reset()
                return .unavailable(reason: String(localized: "Meters unavailable for DoP DSD output"))
            }
            return distributedFrame ?? analyzeLocked(isPlaying: isPlaying)
        }
    }

    func consumeDistributedFrame() -> AudioTelemetryFrame {
        analyzerLock.withLock {
            let frame: AudioTelemetryFrame
            if isDoPActive.load(ordering: .acquiring) {
                loudness.reset()
                frame = .unavailable(reason: String(localized: "Meters unavailable for DoP DSD output"))
            } else {
                frame = analyzeLocked(isPlaying: true)
            }
            distributedFrame = frame
            return frame
        }
    }

    private func analyzeLocked(isPlaying: Bool) -> AudioTelemetryFrame {
        if flushRequested.exchange(false, ordering: .acquiringAndReleasing) {
            // Skip only samples queued before the seek. Preserve new audio already in the ring.
            let boundary = flushBoundary.load(ordering: .acquiring)
            let read = readIndex.load(ordering: .relaxed)
            if boundary &- read <= UInt64(Self.ringCapacityFrames) {
                readIndex.store(boundary, ordering: .releasing)
            }
            meter = AudioMeterDetector()
            loudness.flushTransientState()
            rollingLeft = Array(repeating: 0, count: rollingLeft.count)
            rollingRight = Array(repeating: 0, count: rollingRight.count)
            peakHoldCounterL = 0
            peakHoldCounterR = 0
            rollingFilled = 0
            smoothedRMSL = 0
            smoothedRMSR = 0
            peakHoldL = -96
            peakHoldR = -96
            smoothedBands48 = Array(repeating: 0, count: 48)
        }

        let sr = Double(bitPattern: sampleRateBits.load(ordering: .relaxed))
        let effectiveSR = sr > 0 ? sr : 44_100.0

        let w = writeIndex.load(ordering: .acquiring)
        var r = readIndex.load(ordering: .relaxed)
        let available = Int(w &- r)

        if available == 0 || !isPlaying {
            // Smooth decay toward silence when paused or waiting for frames
            smoothedRMSL *= 0.72
            smoothedRMSR *= 0.72
            for i in 0..<48 {
                smoothedBands48[i] *= 0.75
            }
            if peakHoldCounterL > 0 { peakHoldCounterL -= 1 } else { peakHoldL = max(-96, peakHoldL - 1.5) }
            if peakHoldCounterR > 0 { peakHoldCounterR -= 1 } else { peakHoldR = max(-96, peakHoldR - 1.5) }
            meter.relaxStereoField()
            loudness.relaxMomentaryAndShortTerm()
            return buildFrame(sampleRate: effectiveSR)
        }

        // Read every available pair before the FFT window is truncated or the producer
        // is allowed to overwrite this range. No UI timer coefficients enter the detector.
        let start = r
        let left = leftRing, right = rightRing
        var loudnessStart = start
        if programmeResetRequested.exchange(false, ordering: .acquiringAndReleasing) {
            // Only audio belonging to the new track may enter its figures.
            let boundary = programmeBoundary.load(ordering: .acquiring)
            loudness.reset()
            meter.resetPeaks()
            if boundary &- start <= UInt64(available) { loudnessStart = boundary }
        }
        meter.process(frameCount: available, sampleRate: effectiveSR) { offset in
            let index = Int((start &+ UInt64(offset)) & Self.ringMask)
            return (left[index], right[index])
        }
        loudness.process(frameCount: Int(w &- loudnessStart), sampleRate: effectiveSR) { offset in
            let index = Int((loudnessStart &+ UInt64(offset)) & Self.ringMask)
            return (left[index], right[index])
        }

        // Keep only the most recent window if the consumer lagged.
        let n = Self.fftSize(for: effectiveSR)
        if rollingLeft.count != n { useTransform(of: n) }
        if available > n {
            r = w &- UInt64(n)
        }
        let toRead = Int(w &- r)

        // Shift existing rolling window left if toRead < n
        if toRead < n {
            let keep = n - toRead
            let byteCount = keep * MemoryLayout<Float>.stride
            rollingLeft.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                memmove(base, base.advanced(by: toRead), byteCount)
            }
            rollingRight.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                memmove(base, base.advanced(by: toRead), byteCount)
            }
        }

        let writeOffset = n - toRead
        let startIdx = Int(r & Self.ringMask)
        let firstChunk = min(toRead, Self.ringCapacityFrames - startIdx)
        rollingLeft.withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.advanced(by: writeOffset).update(from: leftRing.advanced(by: startIdx), count: firstChunk)
        }
        rollingRight.withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.advanced(by: writeOffset).update(from: rightRing.advanced(by: startIdx), count: firstChunk)
        }
        let secondChunk = toRead - firstChunk
        if secondChunk > 0 {
            rollingLeft.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: writeOffset + firstChunk).update(from: leftRing, count: secondChunk)
            }
            rollingRight.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: writeOffset + firstChunk).update(from: rightRing, count: secondChunk)
            }
        }

        readIndex.store(w, ordering: .releasing)
        rollingFilled = min(n, rollingFilled + toRead)

        // Compute stereo RMS over the latest window and integrate (~300 ms ballistic smoothing at 30 Hz).
        var rmsL: Float = 0
        var rmsR: Float = 0
        vDSP_rmsqv(rollingLeft, 1, &rmsL, vDSP_Length(n))
        vDSP_rmsqv(rollingRight, 1, &rmsR, vDSP_Length(n))

        let alpha: Float = 0.28 // ~300 ms time constant at ~30 Hz
        smoothedRMSL = smoothedRMSL * (1.0 - alpha) + rmsL * alpha
        smoothedRMSR = smoothedRMSR * (1.0 - alpha) + rmsR * alpha

        let currentDB_L = rmsToDBFS(smoothedRMSL)
        let currentDB_R = rmsToDBFS(smoothedRMSR)

        if currentDB_L >= peakHoldL {
            peakHoldL = currentDB_L
            peakHoldCounterL = 22 // ~730 ms hold at 30 Hz
        } else if peakHoldCounterL > 0 {
            peakHoldCounterL -= 1
        } else {
            peakHoldL = max(currentDB_L, peakHoldL - 0.9)
        }

        if currentDB_R >= peakHoldR {
            peakHoldR = currentDB_R
            peakHoldCounterR = 22
        } else if peakHoldCounterR > 0 {
            peakHoldCounterR -= 1
        } else {
            peakHoldR = max(currentDB_R, peakHoldR - 0.9)
        }

        // One complex transform measures both channels: left as the real part, right as the imaginary part.
        if let fftSetup, rollingFilled >= n / 2 {
            vDSP_vmul(rollingLeft, 1, hannWindow, 1, &windowedLeft, 1, vDSP_Length(n))
            vDSP_vmul(rollingRight, 1, hannWindow, 1, &windowedRight, 1, vDSP_Length(n))
            windowedLeft.withUnsafeMutableBufferPointer { real in
                windowedRight.withUnsafeMutableBufferPointer { imag in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imag.baseAddress!)
                    vDSP_fft_zip(fftSetup, &split, 1, vDSP_Length(n.trailingZeroBitCount), FFTDirection(FFT_FORWARD))
                }
            }
            bandSpectrum.measure(real: windowedLeft, imag: windowedRight, sampleRate: effectiveSR)
            for band in 0..<48 {
                // Map -72 dBFS...0 dBFS into 0...1
                let normalized = min(max((bandSpectrum.levels[band] + 72.0) / 72.0, 0.0), 1.0)
                // Fast attack, smooth release
                if normalized >= smoothedBands48[band] {
                    smoothedBands48[band] = smoothedBands48[band] * 0.25 + normalized * 0.75
                } else {
                    smoothedBands48[band] = smoothedBands48[band] * 0.76 + normalized * 0.24
                }
            }
        }

        return buildFrame(sampleRate: effectiveSR)
    }

    private func buildFrame(sampleRate: Double) -> AudioTelemetryFrame {
        var bands24 = [Float](repeating: 0, count: 24)
        for i in 0..<24 {
            bands24[i] = max(smoothedBands48[i * 2], smoothedBands48[i * 2 + 1])
        }
        var frame = AudioTelemetryFrame(
            spectrum48: smoothedBands48,
            spectrum24: bands24,
            leftRMSdBFS: rmsToDBFS(smoothedRMSL),
            rightRMSdBFS: rmsToDBFS(smoothedRMSR),
            leftPeakHolddBFS: peakHoldL,
            rightPeakHolddBFS: peakHoldR,
            sampleRate: sampleRate,
            isAvailable: true,
            unavailableReason: nil
        )
        meter.apply(to: &frame)
        loudness.apply(to: &frame)
        return frame
    }

    private func rmsToDBFS(_ rms: Float) -> Float {
        guard rms > 1.58489e-5 else { return -96.0 }
        return max(-96.0, min(0.0, 20.0 * log10f(rms)))
    }
}

/// 48 logarithmic bands from 28 Hz to 20 kHz. Each shows the loudest tone in it, in the louder channel: a full-scale
/// sine reads 0 dBFS at every frequency and sample rate, on one side, on both, or with one side inverted.
struct BandSpectrum {
    private(set) var levels = [Float](repeating: -96, count: 48)
    private var bins: [Float] = []

    static func edge(_ index: Int, sampleRate: Double) -> Double {
        let top = max(56, min(20_000, sampleRate * 0.5))
        return 28 * pow(top / 28, Double(index) / 48)
    }

    /// Takes the transform of `hann * (left + i * right)`.
    mutating func measure(real: [Float], imag: [Float], sampleRate: Double) {
        let n = real.count
        let binHz = sampleRate / Double(n)
        let last = min(n / 2 - 1, Int(Self.edge(48, sampleRate: sampleRate) / binHz) + 2)
        if bins.count != last + 1 { bins = [Float](repeating: 0, count: last + 1) }
        // A sine of amplitude 1 has a magnitude of n / 4 behind a Hann window.
        let scale = 2 / Float(n)
        for k in 1...last {
            let a = real[k], b = imag[k], c = real[n - k], d = imag[n - k]
            let left = (a + c) * (a + c) + (b - d) * (b - d)
            let right = (b + d) * (b + d) + (a - c) * (a - c)
            bins[k] = max(left, right).squareRoot() * scale
        }
        bins[0] = 0

        var band = 0
        var bandEnd = Self.edge(1, sampleRate: sampleRate) / binHz
        for index in 0..<48 {
            // Bands narrower than a bin read the curve between two bins.
            let middle = (Self.edge(index, sampleRate: sampleRate) + Self.edge(index + 1, sampleRate: sampleRate)) / 2 / binHz
            let below = min(last - 1, Int(middle))
            let share = Float(middle - Double(below))
            levels[index] = min(1, max(0, bins[below] + (bins[below + 1] - bins[below]) * share))
        }
        let start = Self.edge(0, sampleRate: sampleRate) / binHz
        for k in 1..<last {
            var position = Double(k)
            var level = bins[k]
            let before = bins[k - 1], after = bins[k + 1]
            if level > before, level >= after, level > 0 {
                // A tone between two bins is up to 1.4 dB louder than either shows. The two tell where it is.
                let ratio = Double(max(before, after) / level)
                let offset = min(0.5, max(0, (2 * ratio - 1) / (ratio + 1)))
                if offset > 1e-6 {
                    level *= Float(.pi * offset * (1 - offset * offset) / sin(.pi * offset))
                    position += after >= before ? offset : -offset
                }
            }
            guard position >= start else { continue }
            while band < 48, position >= bandEnd {
                band += 1
                if band < 48 { bandEnd = Self.edge(band + 1, sampleRate: sampleRate) / binHz }
            }
            guard band < 48 else { break }
            levels[band] = max(levels[band], level)
        }
        for index in 0..<48 { levels[index] = levels[index] > 1.6e-5 ? 20 * log10f(levels[index]) : -96 }
    }
}
