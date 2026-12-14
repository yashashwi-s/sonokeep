import Accelerate
import AVFoundation
import Foundation
import os
import SonoKeepCore

/// Metadata summary returned when loading an impulse response `.wav` / `.aiff` / `.caf` file.
public struct LoadedImpulseInfo: Sendable, Hashable {
    public var filePath: String
    public var displayName: String
    public var originalSampleRate: Double
    public var targetSampleRate: Double
    public var channelCount: Int
    public var frameCount: Int
    public var normalizationGainLinear: Float
    /// Downsampled peak waveform buckets (`0...1`) for rendering the IR decay curve in the UI.
    public var waveformPreview: [Float]

    public init(
        filePath: String,
        displayName: String,
        originalSampleRate: Double,
        targetSampleRate: Double,
        channelCount: Int,
        frameCount: Int,
        normalizationGainLinear: Float,
        waveformPreview: [Float]
    ) {
        self.filePath = filePath
        self.displayName = displayName
        self.originalSampleRate = originalSampleRate
        self.targetSampleRate = targetSampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.normalizationGainLinear = normalizationGainLinear
        self.waveformPreview = waveformPreview
    }
}

/// Errors thrown while loading an impulse response file for convolution.
public enum ConvolutionError: LocalizedError, Sendable {
    case unreadableFile(String)
    case emptyImpulse
    case invalidImpulseLength

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let detail):
            return "Could not read impulse response file: \(detail)"
        case .emptyImpulse:
            return "Impulse response file contains no audio frames."
        case .invalidImpulseLength:
            return "Impulse response length is invalid."
        }
    }
}

/// Real-time-safe uniformly partitioned overlap-add FFT convolution engine using Apple Accelerate `vDSP`.
///
/// Design invariants:
/// - **Zero heap allocations on the audio thread (`processStereo`)**: all FFT scratch buffers, delay lines,
///   and overlap-add accumulators are pre-allocated inside the active `CompiledKernel` snapshot before swapping.
/// - **Non-blocking audio thread**: uses `os_unfair_lock_trylock`; if the UI thread is mid-swap, passes audio dry
///   for that single callback rather than ever priority-inverting.
/// - **Automatic resampling & energy normalization**: loads mono or stereo `.wav`/`.aiff`/`.caf` IRs (REW, AutoEQ
///   convolution exports, room correction filters) and adapts seamlessly to stream sample rate changes (`44.1–192 kHz`).
public final class ConvolutionEngine: @unchecked Sendable {
    /// Partition block size `B` (FFT size is `2 * B = 1024`, ~11.6 ms at 44.1 kHz).
    public static let blockSize: Int = 512
    public static let fftSize: Int = blockSize * 2 // 1024
    public static let fftLog2: vDSP_Length = 10    // log2(1024) = 10
    public static let halfFFT: Int = fftSize / 2   // 512
    /// Maximum IR length supported in real-time (~3.0 seconds at 44.1 kHz, ~1.4 seconds at 96 kHz).
    public static let maxImpulseFrames: Int = 131_072

    /// Immutable compiled kernel + pre-allocated audio-thread working state.
    private final class CompiledKernel {
        let fftSetup: FFTSetup
        let partitionCount: Int
        let sampleRate: Double
        // Pre-transformed frequency-domain IR partitions (each holds `halfFFT` floats for real & imag)
        let irLeftReal: [[Float]]
        let irLeftImag: [[Float]]
        let irRightReal: [[Float]]
        let irRightImag: [[Float]]

        // Frequency-domain circular delay line (FDL) of recent input blocks
        var fdlLeftReal: [[Float]]
        var fdlLeftImag: [[Float]]
        var fdlRightReal: [[Float]]
        var fdlRightImag: [[Float]]
        var fdlWriteIndex: Int = 0

        // Time-domain block accumulation & overlap-add output buffers (size = blockSize / fftSize)
        var inAccumLeft: [Float]
        var inAccumRight: [Float]
        var inAccumCount: Int = 0

        var outReadyLeft: [Float]
        var outReadyRight: [Float]
        var overlapTailLeft: [Float]
        var overlapTailRight: [Float]
        var outReadIndex: Int = 0
        var hasPrimedBlock: Bool = false

        // Pre-allocated FFT scratch buffers (zero allocations on audio thread)
        var scratchTime: [Float]
        var scratchReal: [Float]
        var scratchImag: [Float]
        var accumReal: [Float]
        var accumImag: [Float]

        init?(leftIR: [Float], rightIR: [Float], sampleRate: Double) {
            guard !leftIR.isEmpty, leftIR.count == rightIR.count else { return nil }
            guard let setup = vDSP_create_fftsetup(ConvolutionEngine.fftLog2, FFTRadix(kFFTRadix2)) else {
                return nil
            }
            self.fftSetup = setup
            self.sampleRate = sampleRate

            let B = ConvolutionEngine.blockSize
            let N = ConvolutionEngine.fftSize
            let half = ConvolutionEngine.halfFFT
            let cappedCount = min(leftIR.count, ConvolutionEngine.maxImpulseFrames)
            let pCount = max(1, (cappedCount + B - 1) / B)
            self.partitionCount = pCount

            // Scale factor for vDSP_fft_zrip forward (2x) * IR forward (2x) * inverse (N) = 4*N.
            // Pre-scaling IR spectra by 1 / (4*N) guarantees unity gain (unit impulse == exact identity).
            let scale: Float = 1.0 / Float(4 * N)

            var irLR: [[Float]] = []
            var irLI: [[Float]] = []
            var irRR: [[Float]] = []
            var irRI: [[Float]] = []
            irLR.reserveCapacity(pCount)
            irLI.reserveCapacity(pCount)
            irRR.reserveCapacity(pCount)
            irRI.reserveCapacity(pCount)

            var padded = [Float](repeating: 0, count: N)
            var realBuf = [Float](repeating: 0, count: half)
            var imagBuf = [Float](repeating: 0, count: half)

            for p in 0..<pCount {
                let start = p * B
                let end = min(start + B, cappedCount)

                // Transform Left partition
                padded.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
                for i in start..<end { padded[i - start] = leftIR[i] }
                Self.forwardRealFFT(setup: setup, timeIn: padded, realOut: &realBuf, imagOut: &imagBuf, scale: scale)
                irLR.append(realBuf)
                irLI.append(imagBuf)

                // Transform Right partition
                padded.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
                for i in start..<end { padded[i - start] = rightIR[i] }
                Self.forwardRealFFT(setup: setup, timeIn: padded, realOut: &realBuf, imagOut: &imagBuf, scale: scale)
                irRR.append(realBuf)
                irRI.append(imagBuf)
            }

            self.irLeftReal = irLR
            self.irLeftImag = irLI
            self.irRightReal = irRR
            self.irRightImag = irRI

            self.fdlLeftReal = Array(repeating: [Float](repeating: 0, count: half), count: pCount)
            self.fdlLeftImag = Array(repeating: [Float](repeating: 0, count: half), count: pCount)
            self.fdlRightReal = Array(repeating: [Float](repeating: 0, count: half), count: pCount)
            self.fdlRightImag = Array(repeating: [Float](repeating: 0, count: half), count: pCount)

            self.inAccumLeft = [Float](repeating: 0, count: B)
            self.inAccumRight = [Float](repeating: 0, count: B)
            self.outReadyLeft = [Float](repeating: 0, count: B)
            self.outReadyRight = [Float](repeating: 0, count: B)
            self.overlapTailLeft = [Float](repeating: 0, count: B)
            self.overlapTailRight = [Float](repeating: 0, count: B)

            self.scratchTime = [Float](repeating: 0, count: N)
            self.scratchReal = [Float](repeating: 0, count: half)
            self.scratchImag = [Float](repeating: 0, count: half)
            self.accumReal = [Float](repeating: 0, count: half)
            self.accumImag = [Float](repeating: 0, count: half)
        }

        deinit {
            vDSP_destroy_fftsetup(fftSetup)
        }

        func resetState() {
            let B = ConvolutionEngine.blockSize
            let half = ConvolutionEngine.halfFFT
            for p in 0..<partitionCount {
                for i in 0..<half {
                    fdlLeftReal[p][i] = 0
                    fdlLeftImag[p][i] = 0
                    fdlRightReal[p][i] = 0
                    fdlRightImag[p][i] = 0
                }
            }
            fdlWriteIndex = 0
            inAccumCount = 0
            outReadIndex = 0
            hasPrimedBlock = false
            for i in 0..<B {
                inAccumLeft[i] = 0
                inAccumRight[i] = 0
                outReadyLeft[i] = 0
                outReadyRight[i] = 0
                overlapTailLeft[i] = 0
                overlapTailRight[i] = 0
            }
        }

        private static func forwardRealFFT(
            setup: FFTSetup,
            timeIn: [Float],
            realOut: inout [Float],
            imagOut: inout [Float],
            scale: Float
        ) {
            let half = ConvolutionEngine.halfFFT
            timeIn.withUnsafeBufferPointer { timeBuf in
                realOut.withUnsafeMutableBufferPointer { rBuf in
                    imagOut.withUnsafeMutableBufferPointer { iBuf in
                        var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                        timeBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                        }
                        vDSP_fft_zrip(setup, &split, 1, ConvolutionEngine.fftLog2, FFTDirection(FFT_FORWARD))
                        if scale != 1.0 {
                            var s = scale
                            vDSP_vsmul(rBuf.baseAddress!, 1, &s, rBuf.baseAddress!, 1, vDSP_Length(half))
                            vDSP_vsmul(iBuf.baseAddress!, 1, &s, iBuf.baseAddress!, 1, vDSP_Length(half))
                        }
                    }
                }
            }
        }

        /// Executes one partitioned overlap-add block (`blockSize` samples in -> `blockSize` samples out).
        func processOneBlock() {
            let B = ConvolutionEngine.blockSize
            let N = ConvolutionEngine.fftSize

            // 1. FFT current Left block into FDL[fdlWriteIndex]
            for i in 0..<B { scratchTime[i] = inAccumLeft[i] }
            for i in B..<N { scratchTime[i] = 0 }
            Self.forwardRealFFT(
                setup: fftSetup,
                timeIn: scratchTime,
                realOut: &fdlLeftReal[fdlWriteIndex],
                imagOut: &fdlLeftImag[fdlWriteIndex],
                scale: 1.0
            )

            // 2. FFT current Right block into FDL[fdlWriteIndex]
            for i in 0..<B { scratchTime[i] = inAccumRight[i] }
            for i in B..<N { scratchTime[i] = 0 }
            Self.forwardRealFFT(
                setup: fftSetup,
                timeIn: scratchTime,
                realOut: &fdlRightReal[fdlWriteIndex],
                imagOut: &fdlRightImag[fdlWriteIndex],
                scale: 1.0
            )

            // 3. Convolve Left channel in frequency domain & inverse FFT
            convolveChannel(
                fdlReal: fdlLeftReal,
                fdlImag: fdlLeftImag,
                irReal: irLeftReal,
                irImag: irLeftImag,
                outReady: &outReadyLeft,
                overlapTail: &overlapTailLeft
            )

            // 4. Convolve Right channel in frequency domain & inverse FFT
            convolveChannel(
                fdlReal: fdlRightReal,
                fdlImag: fdlRightImag,
                irReal: irRightReal,
                irImag: irRightImag,
                outReady: &outReadyRight,
                overlapTail: &overlapTailRight
            )

            fdlWriteIndex = (fdlWriteIndex + 1) % partitionCount
            outReadIndex = 0
            hasPrimedBlock = true
        }

        private func convolveChannel(
            fdlReal: [[Float]],
            fdlImag: [[Float]],
            irReal: [[Float]],
            irImag: [[Float]],
            outReady: inout [Float],
            overlapTail: inout [Float]
        ) {
            let B = ConvolutionEngine.blockSize
            let half = ConvolutionEngine.halfFFT

            for k in 0..<half {
                accumReal[k] = 0
                accumImag[k] = 0
            }

            // Sum X[current - p] * H[p] across all partitions
            for p in 0..<partitionCount {
                let idx = (fdlWriteIndex - p + partitionCount) % partitionCount
                let xr = fdlReal[idx]
                let xi = fdlImag[idx]
                let hr = irReal[p]
                let hi = irImag[p]

                // Packed bin 0: DC (realp[0]) and Nyquist (imagp[0]) are purely real
                accumReal[0] += xr[0] * hr[0]
                accumImag[0] += xi[0] * hi[0]

                for k in 1..<half {
                    let a = xr[k]
                    let b = xi[k]
                    let c = hr[k]
                    let d = hi[k]
                    accumReal[k] += a * c - b * d
                    accumImag[k] += a * d + b * c
                }
            }

            // Inverse real FFT into scratchTime
            accumReal.withUnsafeMutableBufferPointer { rBuf in
                accumImag.withUnsafeMutableBufferPointer { iBuf in
                    scratchTime.withUnsafeMutableBufferPointer { timeBuf in
                        var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                        vDSP_fft_zrip(fftSetup, &split, 1, ConvolutionEngine.fftLog2, FFTDirection(FFT_INVERSE))
                        timeBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                            vDSP_ztoc(&split, 1, complexPtr, 2, vDSP_Length(half))
                        }
                    }
                }
            }

            // Overlap-add: first B samples + previous tail -> outReady; second B samples -> new tail
            for i in 0..<B {
                outReady[i] = scratchTime[i] + overlapTail[i]
                overlapTail[i] = scratchTime[i + B]
            }
        }
    }

    private var lock = os_unfair_lock()
    private var kernel: CompiledKernel? = nil
    private var sourceLeftIR: [Float] = []
    private var sourceRightIR: [Float] = []
    private var sourceSampleRate: Double = 44_100
    private var currentSampleRate: Double = 44_100
    private var settings: ConvolutionSettings = ConvolutionSettings()
    private var loadedInfo: LoadedImpulseInfo? = nil
    private var isProtectedBypassed: Bool = false

    // Fast lock-free atomic flag for SignalPath / limiter checks
    private let activeFlag = CompatAtomicBool(false)

    public init(sampleRate: Double = 44_100) {
        self.currentSampleRate = max(8_000, sampleRate)
    }

    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    public var currentSettings: ConvolutionSettings {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return settings
    }

    public var currentLoadedInfo: LoadedImpulseInfo? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return loadedInfo
    }

    /// Latency introduced by block-buffered partitioned convolution (`blockSize` samples).
    public var latencyMilliseconds: Double {
        os_unfair_lock_lock(&lock)
        let active = settings.isEffectivelyActive && kernel != nil && !isProtectedBypassed
        let sr = currentSampleRate
        os_unfair_lock_unlock(&lock)
        guard active, sr > 0 else { return 0 }
        return (Double(Self.blockSize) / sr) * 1000.0
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        isProtectedBypassed = bypassed
        updateActiveFlagLocked()
        os_unfair_lock_unlock(&lock)
    }

    public func updateSettings(_ newSettings: ConvolutionSettings) {
        os_unfair_lock_lock(&lock)
        let autoNormChanged = newSettings.autoNormalizeGain != settings.autoNormalizeGain
        settings = newSettings
        let srcL = sourceLeftIR
        let srcR = sourceRightIR
        let srcSR = sourceSampleRate
        let curSR = currentSampleRate
        os_unfair_lock_unlock(&lock)

        if autoNormChanged && !srcL.isEmpty {
            rebuildKernel(
                sourceLeft: srcL,
                sourceRight: srcR,
                sourceSampleRate: srcSR,
                targetSampleRate: curSR,
                autoNormalize: newSettings.autoNormalizeGain
            )
        } else {
            os_unfair_lock_lock(&lock)
            updateActiveFlagLocked()
            os_unfair_lock_unlock(&lock)
        }
    }

    public func clearImpulse() {
        os_unfair_lock_lock(&lock)
        kernel = nil
        sourceLeftIR = []
        sourceRightIR = []
        loadedInfo = nil
        settings.impulseFilePath = nil
        settings.impulseDisplayName = ""
        settings.isEnabled = false
        settings.sourceSampleRateHz = 0
        settings.sourceChannelCount = 0
        settings.sourceFrameCount = 0
        updateActiveFlagLocked()
        os_unfair_lock_unlock(&lock)
    }

    public func updateSampleRate(_ newRate: Double) {
        let clamped = max(8_000, newRate)
        os_unfair_lock_lock(&lock)
        guard abs(clamped - currentSampleRate) > 1.0 else {
            os_unfair_lock_unlock(&lock)
            return
        }
        currentSampleRate = clamped
        let srcL = sourceLeftIR
        let srcR = sourceRightIR
        let srcSR = sourceSampleRate
        let autoNorm = settings.autoNormalizeGain
        os_unfair_lock_unlock(&lock)

        if !srcL.isEmpty {
            rebuildKernel(
                sourceLeft: srcL,
                sourceRight: srcR,
                sourceSampleRate: srcSR,
                targetSampleRate: clamped,
                autoNormalize: autoNorm
            )
        }
    }

    public func reset() {
        os_unfair_lock_lock(&lock)
        kernel?.resetState()
        os_unfair_lock_unlock(&lock)
    }

    /// Loads an impulse response `.wav` / `.aiff` / `.caf` file from disk, resamples to active stream rate,
    /// and compiles its partitioned FFT kernel off the audio thread.
    @discardableResult
    public func loadImpulseFile(at url: URL) throws -> LoadedImpulseInfo {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw ConvolutionError.unreadableFile(error.localizedDescription)
        }

        let fileFormat = audioFile.processingFormat
        let sourceFrames = Int(audioFile.length)
        guard sourceFrames > 0 else {
            throw ConvolutionError.emptyImpulse
        }

        let cappedReadFrames = min(sourceFrames, Self.maxImpulseFrames * 2)
        guard let readFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: fileFormat.sampleRate,
            channels: min(2, max(1, fileFormat.channelCount)),
            interleaved: false
        ), let buffer = AVAudioPCMBuffer(pcmFormat: readFormat, frameCapacity: AVAudioFrameCount(cappedReadFrames)) else {
            throw ConvolutionError.invalidImpulseLength
        }

        do {
            try audioFile.read(into: buffer, frameCount: AVAudioFrameCount(cappedReadFrames))
        } catch {
            throw ConvolutionError.unreadableFile(error.localizedDescription)
        }

        let framesRead = Int(buffer.frameLength)
        guard framesRead > 0, let channelData = buffer.floatChannelData else {
            throw ConvolutionError.emptyImpulse
        }

        let left = Array(UnsafeBufferPointer(start: channelData[0], count: framesRead))
        let right: [Float]
        if readFormat.channelCount >= 2 {
            right = Array(UnsafeBufferPointer(start: channelData[1], count: framesRead))
        } else {
            right = left
        }

        return try loadRawImpulse(
            left: left,
            right: right,
            sampleRate: fileFormat.sampleRate,
            filePath: url.path,
            displayName: url.deletingPathExtension().lastPathComponent
        )
    }

    /// Loads raw float mono/stereo impulse samples directly (used by both `loadImpulseFile` and unit tests).
    @discardableResult
    public func loadRawImpulse(
        left: [Float],
        right: [Float]? = nil,
        sampleRate: Double,
        filePath: String = "memory://impulse.wav",
        displayName: String = "Custom Impulse"
    ) throws -> LoadedImpulseInfo {
        guard !left.isEmpty else { throw ConvolutionError.emptyImpulse }
        let rightChannel = right ?? left
        guard rightChannel.count == left.count else { throw ConvolutionError.invalidImpulseLength }

        os_unfair_lock_lock(&lock)
        let targetSR = currentSampleRate
        let autoNorm = settings.autoNormalizeGain
        sourceLeftIR = left
        sourceRightIR = rightChannel
        sourceSampleRate = max(8_000, sampleRate)
        settings.impulseFilePath = filePath
        settings.impulseDisplayName = displayName
        settings.sourceSampleRateHz = Int(sampleRate.rounded())
        settings.sourceChannelCount = right == nil ? 1 : 2
        settings.sourceFrameCount = left.count
        os_unfair_lock_unlock(&lock)

        let normGain = rebuildKernel(
            sourceLeft: left,
            sourceRight: rightChannel,
            sourceSampleRate: max(8_000, sampleRate),
            targetSampleRate: targetSR,
            autoNormalize: autoNorm
        )

        let preview = Self.impulseWaveformPreview(samples: left, buckets: 64)
        let info = LoadedImpulseInfo(
            filePath: filePath,
            displayName: displayName,
            originalSampleRate: sampleRate,
            targetSampleRate: targetSR,
            channelCount: right == nil ? 1 : 2,
            frameCount: left.count,
            normalizationGainLinear: normGain,
            waveformPreview: preview
        )
        os_unfair_lock_lock(&lock)
        loadedInfo = info
        os_unfair_lock_unlock(&lock)
        return info
    }

    @discardableResult
    private func rebuildKernel(
        sourceLeft: [Float],
        sourceRight: [Float],
        sourceSampleRate: Double,
        targetSampleRate: Double,
        autoNormalize: Bool
    ) -> Float {
        var resampledL = Self.resampleLinear(sourceLeft, from: sourceSampleRate, to: targetSampleRate)
        var resampledR = Self.resampleLinear(sourceRight, from: sourceSampleRate, to: targetSampleRate)

        if resampledL.count > Self.maxImpulseFrames {
            resampledL = Array(resampledL.prefix(Self.maxImpulseFrames))
            resampledR = Array(resampledR.prefix(Self.maxImpulseFrames))
        }

        // Preserve energy across sample-rate changes (`h_new = h_old * (srcSR / dstSR)`)
        let srGain = Float(sourceSampleRate / max(8_000, targetSampleRate))
        if abs(srGain - 1.0) > 1e-4 {
            for i in 0..<resampledL.count {
                resampledL[i] *= srGain
                resampledR[i] *= srGain
            }
        }

        // Auto-normalize using L2 energy norm (clamped so quiet/unit impulses aren't over-boosted)
        var normGain: Float = 1.0
        if autoNormalize {
            var energyL: Float = 0
            var energyR: Float = 0
            vDSP_svesq(resampledL, 1, &energyL, vDSP_Length(resampledL.count))
            vDSP_svesq(resampledR, 1, &energyR, vDSP_Length(resampledR.count))
            let maxL2 = sqrt(max(energyL, energyR))
            if maxL2 > 1.0001 {
                normGain = 1.0 / maxL2
                var g = normGain
                vDSP_vsmul(resampledL, 1, &g, &resampledL, 1, vDSP_Length(resampledL.count))
                vDSP_vsmul(resampledR, 1, &g, &resampledR, 1, vDSP_Length(resampledR.count))
            }
        }

        let compiled = CompiledKernel(leftIR: resampledL, rightIR: resampledR, sampleRate: targetSampleRate)
        os_unfair_lock_lock(&lock)
        self.kernel = compiled
        updateActiveFlagLocked()
        os_unfair_lock_unlock(&lock)
        return normGain
    }

    private func updateActiveFlagLocked() {
        let active = !isProtectedBypassed && settings.isEffectivelyActive && kernel != nil
        activeFlag.store(active, ordering: .releasing)
    }

    /// Real-time audio-thread stereo processing. Zero heap allocations; non-blocking trylock.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard activeFlag.load(ordering: .acquiring) else { return }
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }

        guard !isProtectedBypassed,
              settings.isEffectivelyActive,
              let k = kernel else {
            return
        }

        let B = Self.blockSize
        let wet = Float(min(1.0, max(0.0, settings.wetDryMix)))
        let dry = 1.0 - wet
        let outGain = powf(10.0, Float(settings.gainDb) / 20.0)

        for i in 0..<frameCount {
            let dryL = left[i]
            let dryR = right[i]

            k.inAccumLeft[k.inAccumCount] = dryL
            k.inAccumRight[k.inAccumCount] = dryR
            k.inAccumCount += 1

            let wetL: Float
            let wetR: Float
            if k.hasPrimedBlock && k.outReadIndex < B {
                wetL = k.outReadyLeft[k.outReadIndex] * outGain
                wetR = k.outReadyRight[k.outReadIndex] * outGain
                k.outReadIndex += 1
            } else {
                wetL = 0
                wetR = 0
            }

            if k.inAccumCount == B {
                k.processOneBlock()
                k.inAccumCount = 0
            }

            left[i] = dry * dryL + wet * wetL
            right[i] = dry * dryR + wet * wetR
        }
    }

    /// Linearly resamples an impulse response between sample rates (off-thread during IR load).
    public static func resampleLinear(_ samples: [Float], from srcRate: Double, to dstRate: Double) -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard abs(srcRate - dstRate) > 1.0 else { return samples }
        let ratio = srcRate / max(1.0, dstRate)
        let outCount = max(1, Int((Double(samples.count) / ratio).rounded()))
        var out = [Float](repeating: 0, count: outCount)
        let lastIdx = samples.count - 1
        for i in 0..<outCount {
            let srcPos = Double(i) * ratio
            let idx = Int(srcPos)
            if idx >= lastIdx {
                out[i] = samples[lastIdx]
            } else {
                let frac = Float(srcPos - Double(idx))
                out[i] = samples[idx] * (1.0 - frac) + samples[idx + 1] * frac
            }
        }
        return out
    }

    /// Computes normalized peak magnitude buckets (`0...1`) for plotting an impulse response in SwiftUI.
    public static func impulseWaveformPreview(samples: [Float], buckets: Int = 64) -> [Float] {
        guard !samples.isEmpty, buckets > 0 else { return [] }
        var result = [Float](repeating: 0, count: buckets)
        var maxPeak: Float = 1e-6
        let step = Double(samples.count) / Double(buckets)
        for b in 0..<buckets {
            let s = Int(Double(b) * step)
            let e = max(s + 1, min(samples.count, Int(Double(b + 1) * step)))
            var peak: Float = 0
            for i in s..<e {
                let v = abs(samples[i])
                if v > peak { peak = v }
            }
            result[b] = peak
            if peak > maxPeak { maxPeak = peak }
        }
        for b in 0..<buckets {
            result[b] /= maxPeak
        }
        return result
    }
}
