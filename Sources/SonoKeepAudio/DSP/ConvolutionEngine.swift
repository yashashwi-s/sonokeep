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
            return String(localized: "Could not read impulse response file: \(detail)")
        case .emptyImpulse:
            return String(localized: "Impulse response file contains no audio frames.")
        case .invalidImpulseLength:
            return String(localized: "Impulse response length is invalid.")
        }
    }
}

/// Real-time-safe uniformly partitioned overlap-add FFT convolution engine using Apple Accelerate `vDSP`.
///
/// Design invariants:
/// - **Zero heap allocations on the audio thread (`processStereo`)**: all FFT scratch buffers, delay lines,
///   and overlap-add accumulators are pre-allocated inside the active `CompiledKernel` snapshot before swapping.
/// - **Non-blocking audio thread**: uses `os_unfair_lock_trylock` and asks again for some millionths of a second. Only if another
///   thread was stopped while holding the lock, that single callback passes dry rather than ever priority-inverting.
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

    /// Compiled kernel plus the audio thread's working state. Everything lives in flat buffers allocated up front,
    /// so processing touches no Swift arrays, does no reference counting and never allocates.
    private final class CompiledKernel {
        private let fftSetup: FFTSetup
        private let partitionCount: Int
        // `partitionCount * halfFFT` floats each: impulse spectra, and the spectra of recent input blocks.
        private let impulse: StereoSpectra
        private let history: StereoSpectra
        private var historyWriteIndex: Int = 0

        private let inputLeft: UnsafeMutablePointer<Float>
        private let inputRight: UnsafeMutablePointer<Float>
        private let outputLeft: UnsafeMutablePointer<Float>
        private let outputRight: UnsafeMutablePointer<Float>
        private let tailLeft: UnsafeMutablePointer<Float>
        private let tailRight: UnsafeMutablePointer<Float>
        private let time: UnsafeMutablePointer<Float>
        private let sumReal: UnsafeMutablePointer<Float>
        private let sumImag: UnsafeMutablePointer<Float>
        private var blockIndex: Int = 0
        /// Blocks until the main peak of the impulse has reached the output. Fading in earlier would let its start through,
        /// which is a tick when music is playing.
        private let blocksToPrime: Int
        private var primedBlocks: Int = 0
        /// How many frames a converted impulse starts late; the dry signal waits as long. See `ConvolutionEngine.resample`.
        private let lead: Int
        /// Frames from the start of the filter to its main peak. A linear-phase filter has it in the middle.
        let framesToPeak: Int
        private let waitingLeft: UnsafeMutablePointer<Float>
        private let waitingRight: UnsafeMutablePointer<Float>
        private var waitingIndex: Int = 0

        /// Fades processing in and out when convolution is switched while music plays (0 = untouched input, 1 = processed).
        private(set) var engagement: Float
        private static let engagementStep: Float = 1.0 / Float(ConvolutionEngine.blockSize)

        // Shares of the untouched and the convolved sound. A new gain or mix is reached over `levelFrames`.
        private static let levelFrames = 512
        private var dry: Float = 0
        private var wetGain: Float = 1
        private var hasLevels = false
        private var levelStart: (dry: Float, wet: Float) = (0, 1)
        private var levelTarget: (dry: Float, wet: Float) = (0, 1)
        private var levelFramesLeft = 0

        private struct StereoSpectra {
            let leftReal, leftImag, rightReal, rightImag: UnsafeMutablePointer<Float>
            let count: Int

            init(count: Int) {
                self.count = count
                leftReal = CompiledKernel.zeros(count)
                leftImag = CompiledKernel.zeros(count)
                rightReal = CompiledKernel.zeros(count)
                rightImag = CompiledKernel.zeros(count)
            }

            func clear() {
                leftReal.update(repeating: 0, count: count)
                leftImag.update(repeating: 0, count: count)
                rightReal.update(repeating: 0, count: count)
                rightImag.update(repeating: 0, count: count)
            }

            func deallocate() {
                for p in [leftReal, leftImag, rightReal, rightImag] { p.deallocate() }
            }
        }

        private static func zeros(_ count: Int) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
            p.initialize(repeating: 0, count: count)
            return p
        }

        init?(leftIR: [Float], rightIR: [Float], lead: Int, startsEngaged: Bool) {
            guard !leftIR.isEmpty, leftIR.count == rightIR.count,
                  let setup = vDSP_create_fftsetup(ConvolutionEngine.fftLog2, FFTRadix(kFFTRadix2)) else {
                return nil
            }
            let B = ConvolutionEngine.blockSize
            let N = ConvolutionEngine.fftSize
            let half = ConvolutionEngine.halfFFT
            let frames = min(leftIR.count, ConvolutionEngine.maxImpulseFrames)
            let partitions = max(1, (frames + B - 1) / B)

            fftSetup = setup
            partitionCount = partitions
            self.lead = lead
            waitingLeft = Self.zeros(max(1, lead))
            waitingRight = Self.zeros(max(1, lead))
            impulse = StereoSpectra(count: partitions * half)
            history = StereoSpectra(count: partitions * half)
            inputLeft = Self.zeros(B)
            inputRight = Self.zeros(B)
            outputLeft = Self.zeros(B)
            outputRight = Self.zeros(B)
            tailLeft = Self.zeros(B)
            tailRight = Self.zeros(B)
            time = Self.zeros(N)
            sumReal = Self.zeros(half)
            sumImag = Self.zeros(half)
            engagement = startsEngaged ? 1 : 0
            var peak: Float = 0
            var peakFrame = 0
            for frame in 0..<frames {
                let level = max(abs(leftIR[frame]), abs(rightIR[frame]))
                if level > peak { (peak, peakFrame) = (level, frame) }
            }
            blocksToPrime = 2 + peakFrame / B
            framesToPeak = max(0, peakFrame - lead)

            // Forward FFT (2x) of the signal, forward FFT (2x) of the impulse and the inverse (N) leave a factor of 4N.
            // Folding its inverse into the impulse spectra makes a unit impulse an exact identity.
            var scale: Float = 1.0 / Float(4 * N)
            for p in 0..<partitions {
                let start = p * B
                let count = min(B, frames - start)
                leftIR.withUnsafeBufferPointer {
                    transform($0.baseAddress! + start, count: count, real: impulse.leftReal + p * half, imag: impulse.leftImag + p * half)
                }
                rightIR.withUnsafeBufferPointer {
                    transform($0.baseAddress! + start, count: count, real: impulse.rightReal + p * half, imag: impulse.rightImag + p * half)
                }
            }
            for spectrum in [impulse.leftReal, impulse.leftImag, impulse.rightReal, impulse.rightImag] {
                vDSP_vsmul(spectrum, 1, &scale, spectrum, 1, vDSP_Length(partitions * half))
            }
        }

        deinit {
            impulse.deallocate()
            history.deallocate()
            for p in [inputLeft, inputRight, outputLeft, outputRight, tailLeft, tailRight, time, sumReal, sumImag,
                      waitingLeft, waitingRight] {
                p.deallocate()
            }
            vDSP_destroy_fftsetup(fftSetup)
        }

        /// Clears all signal history. Pass `engaged: true` for a new stream or a seek, where nothing is audible yet, and
        /// `false` when processing has just been switched off, so switching it on again fades in from silence.
        func resetState(engaged: Bool) {
            let B = ConvolutionEngine.blockSize
            history.clear()
            historyWriteIndex = 0
            blockIndex = 0
            primedBlocks = 0
            engagement = engaged ? 1 : 0
            inputLeft.update(repeating: 0, count: B)
            inputRight.update(repeating: 0, count: B)
            outputLeft.update(repeating: 0, count: B)
            outputRight.update(repeating: 0, count: B)
            tailLeft.update(repeating: 0, count: B)
            tailRight.update(repeating: 0, count: B)
            waitingIndex = 0
            waitingLeft.update(repeating: 0, count: max(1, lead))
            waitingRight.update(repeating: 0, count: max(1, lead))
        }

        /// Runs the block in place. `isEngaged == false` fades back to the untouched input; returns `false` once that is done.
        func process(
            left: UnsafeMutablePointer<Float>,
            right: UnsafeMutablePointer<Float>,
            frameCount: Int,
            wet: Float,
            outputGain: Float,
            isEngaged: Bool
        ) -> Bool {
            let B = ConvolutionEngine.blockSize
            let targetDry = 1.0 - wet
            let targetWet = wet * outputGain
            if !hasLevels {
                hasLevels = true
                (dry, wetGain) = (targetDry, targetWet)
            }
            if dry != targetDry || wetGain != targetWet,
               levelFramesLeft == 0 || levelTarget.dry != targetDry || levelTarget.wet != targetWet {
                levelStart = (dry, wetGain)
                levelTarget = (targetDry, targetWet)
                levelFramesLeft = Self.levelFrames
            }
            for i in 0..<frameCount {
                if levelFramesLeft > 0 {
                    levelFramesLeft -= 1
                    let share = roundedFade(1 - Float(levelFramesLeft) / Float(Self.levelFrames))
                    dry = levelStart.dry + (levelTarget.dry - levelStart.dry) * share
                    wetGain = levelStart.wet + (levelTarget.wet - levelStart.wet) * share
                    if levelFramesLeft == 0 { (dry, wetGain) = levelTarget }
                }
                // One broken sample would spoil the sound for the whole length of the filter.
                let inL = left[i].isFinite ? left[i] : 0
                let inR = right[i].isFinite ? right[i] : 0
                // The slot about to be overwritten holds the sample from one block ago: the dry signal, already lined up
                // with the convolved signal. Mixing in the undelayed input instead would comb-filter the music.
                var dryL = inputLeft[blockIndex]
                var dryR = inputRight[blockIndex]
                if lead > 0 {
                    swap(&dryL, &waitingLeft[waitingIndex])
                    swap(&dryR, &waitingRight[waitingIndex])
                    waitingIndex = waitingIndex + 1 == lead ? 0 : waitingIndex + 1
                }
                let processedL = dry * dryL + wetGain * outputLeft[blockIndex]
                let processedR = dry * dryR + wetGain * outputRight[blockIndex]
                inputLeft[blockIndex] = inL
                inputRight[blockIndex] = inR
                blockIndex += 1

                if engagement >= 1, isEngaged {
                    left[i] = processedL
                    right[i] = processedR
                } else {
                    let share = roundedFade(engagement)
                    left[i] = inL + (processedL - inL) * share
                    right[i] = inR + (processedR - inR) * share
                    if !isEngaged {
                        engagement = max(0, engagement - Self.engagementStep)
                    } else if primedBlocks >= blocksToPrime {
                        engagement = min(1, engagement + Self.engagementStep)
                    }
                }

                if blockIndex == B {
                    blockIndex = 0
                    transformBlock()
                }
            }
            if isEngaged || engagement > 0 { return true }
            resetState(engaged: false)
            return false
        }

        private func transform(
            _ samples: UnsafePointer<Float>,
            count: Int,
            real: UnsafeMutablePointer<Float>,
            imag: UnsafeMutablePointer<Float>
        ) {
            let half = ConvolutionEngine.halfFFT
            time.update(from: samples, count: count)
            (time + count).update(repeating: 0, count: ConvolutionEngine.fftSize - count)
            var split = DSPSplitComplex(realp: real, imagp: imag)
            time.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
            }
            vDSP_fft_zrip(fftSetup, &split, 1, ConvolutionEngine.fftLog2, FFTDirection(FFT_FORWARD))
        }

        private func transformBlock() {
            let B = ConvolutionEngine.blockSize
            let offset = historyWriteIndex * ConvolutionEngine.halfFFT
            transform(inputLeft, count: B, real: history.leftReal + offset, imag: history.leftImag + offset)
            transform(inputRight, count: B, real: history.rightReal + offset, imag: history.rightImag + offset)
            convolve(history.leftReal, history.leftImag, impulse.leftReal, impulse.leftImag, output: outputLeft, tail: tailLeft)
            convolve(history.rightReal, history.rightImag, impulse.rightReal, impulse.rightImag, output: outputRight, tail: tailRight)
            historyWriteIndex = (historyWriteIndex + 1) % partitionCount
            primedBlocks = min(blocksToPrime, primedBlocks + 1)
        }

        private func convolve(
            _ xReal: UnsafeMutablePointer<Float>,
            _ xImag: UnsafeMutablePointer<Float>,
            _ hReal: UnsafeMutablePointer<Float>,
            _ hImag: UnsafeMutablePointer<Float>,
            output: UnsafeMutablePointer<Float>,
            tail: UnsafeMutablePointer<Float>
        ) {
            let B = ConvolutionEngine.blockSize
            let half = ConvolutionEngine.halfFFT
            sumReal.update(repeating: 0, count: half)
            sumImag.update(repeating: 0, count: half)
            // Bin 0 packs two purely real values, DC and Nyquist, so it cannot go through the complex multiply.
            var dc: Float = 0
            var nyquist: Float = 0
            var sum = DSPSplitComplex(realp: sumReal, imagp: sumImag)
            var accumulated = sum
            for p in 0..<partitionCount {
                let x = ((historyWriteIndex - p + partitionCount) % partitionCount) * half
                let h = p * half
                dc += xReal[x] * hReal[h]
                nyquist += xImag[x] * hImag[h]
                var a = DSPSplitComplex(realp: xReal + x, imagp: xImag + x)
                var b = DSPSplitComplex(realp: hReal + h, imagp: hImag + h)
                vDSP_zvma(&a, 1, &b, 1, &accumulated, 1, &sum, 1, vDSP_Length(half))
            }
            sumReal[0] = dc
            sumImag[0] = nyquist

            vDSP_fft_zrip(fftSetup, &sum, 1, ConvolutionEngine.fftLog2, FFTDirection(FFT_INVERSE))
            time.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                vDSP_ztoc(&sum, 1, $0, 2, vDSP_Length(half))
            }
            vDSP_vadd(time, 1, tail, 1, output, 1, vDSP_Length(B))
            tail.update(from: time + B, count: B)
        }
    }

    private var lock = os_unfair_lock()
    private var kernel: CompiledKernel? = nil
    /// A new filter waits here until the one in use has faded out.
    private var nextKernel: CompiledKernel? = nil
    /// The filter the audio thread is done with. It is freed on another thread.
    private var finishedKernel: CompiledKernel? = nil
    private var sourceLeftIR: [Float] = []
    private var sourceRightIR: [Float] = []
    private var sourceSampleRate: Double = 44_100
    private var kernelSampleRate: Double = 0
    private var currentSampleRate: Double = 44_100
    private var settings: ConvolutionSettings = ConvolutionSettings()
    private var cachedWet: Float = 1.0
    private var cachedOutputGainLinear: Float = 1.0
    private var loadedInfo: LoadedImpulseInfo? = nil
    private var isProtectedBypassed: Bool = false
    /// Counts the filters asked for. Converting takes a while, and only the latest one asked for may be put to use.
    private var newestBuild: UInt64 = 0
    /// The one the filter in use came from. Two threads may convert for the same one, and the second result is not needed.
    private var installedBuild: UInt64 = 0

    // Fast lock-free atomic flag for SignalPath / limiter checks
    private let activeFlag = CompatAtomicBool(false)
    /// Set while the audio thread still has a fade-out to finish after convolution was switched off.
    private let fadingOutFlag = CompatAtomicBool(false)
    /// Deferred reset requested off-RT while the audio thread is engaged; consumed wait-free on the next `processStereo`.
    private let pendingResetFlag = CompatAtomicBool(false)

    private static func clampedWet(for settings: ConvolutionSettings) -> Float {
        Float(min(1.0, max(0.0, settings.wetDryMix)))
    }

    private static func linearGain(for settings: ConvolutionSettings) -> Float {
        powf(10.0, Float(settings.gainDb) / 20.0)
    }

    public init(sampleRate: Double = 44_100) {
        self.currentSampleRate = max(8_000, sampleRate)
        self.cachedWet = Self.clampedWet(for: settings)
        self.cachedOutputGainLinear = Self.linearGain(for: settings)
    }

    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    /// True while `processStereo` still changes the signal, including the short fade after switching off.
    var isAudioThreadEngaged: Bool {
        activeFlag.load(ordering: .acquiring) || fadingOutFlag.load(ordering: .acquiring)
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

    /// How much later the music is heard: the block-wise convolution (`blockSize` frames), the lead of an impulse converted to
    /// another rate, and the way to the main peak of the filter. The last one is 0.74 s for 65,536 linear-phase taps at 44.1 kHz;
    /// left out, the output closed that much too early and the end of the last song was cut off.
    public var latencyMilliseconds: Double {
        os_unfair_lock_lock(&lock)
        let active = settings.isEffectivelyActive && kernel != nil && !isProtectedBypassed
        let sr = currentSampleRate
        let lead = Self.resampleLead(from: sourceSampleRate, to: sr)
        let secondsToPeak = Double((nextKernel ?? kernel)?.framesToPeak ?? 0) / max(8_000, kernelSampleRate)
        os_unfair_lock_unlock(&lock)
        guard active, sr > 0 else { return 0 }
        return (Double(Self.blockSize + lead) / sr + secondsToPeak) * 1000.0
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        if isProtectedBypassed != bypassed {
            isProtectedBypassed = bypassed
            updateActiveFlagLocked()
            if bypassed {
                // Protected output must be untouched from the very next buffer.
                fadingOutFlag.store(false, ordering: .releasing)
                pendingResetFlag.store(false, ordering: .releasing)
                kernel?.resetState(engaged: false)
            }
        }
        os_unfair_lock_unlock(&lock)
    }

    public func updateSettings(_ newSettings: ConvolutionSettings) {
        os_unfair_lock_lock(&lock)
        let autoNormChanged = newSettings.autoNormalizeGain != settings.autoNormalizeGain
        settings = newSettings
        cachedWet = Self.clampedWet(for: newSettings)
        cachedOutputGainLinear = Self.linearGain(for: newSettings)
        if autoNormChanged { newestBuild &+= 1 }
        let build = newestBuild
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
                autoNormalize: newSettings.autoNormalizeGain,
                build: build
            )
        } else {
            os_unfair_lock_lock(&lock)
            updateActiveFlagLocked()
            os_unfair_lock_unlock(&lock)
        }
    }

    public func clearImpulse() {
        os_unfair_lock_lock(&lock)
        // A filter in use stays for its fade-out; without a file it cannot be switched on again.
        let previous = (kernel, nextKernel)
        if !isAudioThreadEngaged {
            kernel = nil
            pendingResetFlag.store(false, ordering: .releasing)
        }
        nextKernel = nil
        newestBuild &+= 1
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
        withExtendedLifetime(previous) {}
    }

    public func updateSampleRate(_ newRate: Double) {
        let clamped = max(8_000, newRate)
        os_unfair_lock_lock(&lock)
        // Asked again for a rate whose conversion still runs elsewhere, this one does it too: the caller starts a song next.
        let isNewRate = abs(clamped - currentSampleRate) > 1.0
        guard isNewRate || (kernel != nil && kernelSampleRate != currentSampleRate) else {
            os_unfair_lock_unlock(&lock)
            return
        }
        if isNewRate {
            currentSampleRate = clamped
            newestBuild &+= 1
        }
        let build = newestBuild
        let srcL = sourceLeftIR
        let srcR = sourceRightIR
        let srcSR = sourceSampleRate
        let autoNorm = settings.autoNormalizeGain
        let rate = currentSampleRate
        os_unfair_lock_unlock(&lock)

        if !srcL.isEmpty {
            rebuildKernel(
                sourceLeft: srcL,
                sourceRight: srcR,
                sourceSampleRate: srcSR,
                targetSampleRate: rate,
                autoNormalize: autoNorm,
                build: build
            )
        }
    }

    public func reset() {
        if isAudioThreadEngaged {
            // Defer zeroing up to 2 MB of filter history to the audio thread so seeks never contend with `processStereo`.
            pendingResetFlag.store(true, ordering: .releasing)
            return
        }
        os_unfair_lock_lock(&lock)
        let previous: CompiledKernel?
        if isAudioThreadEngaged {
            pendingResetFlag.store(true, ordering: .releasing)
            previous = nil
        } else {
            pendingResetFlag.store(false, ordering: .releasing)
            // A new stream has nothing left to fade out, so a filter chosen meanwhile is in use from its first sample.
            previous = kernel
            if let next = nextKernel {
                kernel = next
                nextKernel = nil
            }
            // Switched off, it stays ready to fade in: at full strength it would begin with the silence of an empty filter.
            kernel?.resetState(engaged: activeFlag.load(ordering: .acquiring))
        }
        os_unfair_lock_unlock(&lock)
        withExtendedLifetime(previous) {}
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

        let format = audioFile.processingFormat
        let sourceFrames = Int(audioFile.length)
        guard sourceFrames > 0 else {
            throw ConvolutionError.emptyImpulse
        }

        // Read in the file's own channel layout: AVAudioFile refuses a buffer with any other channel count.
        let cappedReadFrames = min(sourceFrames, Self.maxImpulseFrames * 8)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(cappedReadFrames)) else {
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

        // A four-channel "true stereo" file is ordered LL, LR, RL, RR. The two same-side responses are 0 and 3.
        let channels = Int(format.channelCount)
        let rightIndex = channels == 4 ? 3 : 1
        let left = Array(UnsafeBufferPointer(start: channelData[0], count: framesRead))
        let right: [Float]? = channels >= 2
            ? Array(UnsafeBufferPointer(start: channelData[rightIndex], count: framesRead))
            : nil

        return try loadRawImpulse(
            left: left,
            right: right,
            sampleRate: format.sampleRate,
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
        displayName: String = String(localized: "Custom Impulse")
    ) throws -> LoadedImpulseInfo {
        guard !left.isEmpty else { throw ConvolutionError.emptyImpulse }
        let rightChannel = right ?? left
        guard rightChannel.count == left.count else { throw ConvolutionError.invalidImpulseLength }
        // One damaged number would turn all music into silence or noise, so such a file is refused and the filter in use stays.
        for channel in [left, rightChannel] {
            var energy: Float = 0
            vDSP_svesq(channel, 1, &energy, vDSP_Length(channel.count))
            guard energy.isFinite else {
                throw ConvolutionError.unreadableFile(CocoaError(.fileReadCorruptFile).localizedDescription)
            }
        }

        var info = LoadedImpulseInfo(
            filePath: filePath,
            displayName: displayName,
            originalSampleRate: sampleRate,
            targetSampleRate: sampleRate,
            channelCount: right == nil ? 1 : 2,
            frameCount: left.count,
            normalizationGainLinear: 1,
            waveformPreview: Self.impulseWaveformPreview(samples: left, buckets: 64)
        )

        os_unfair_lock_lock(&lock)
        let targetSR = currentSampleRate
        let autoNorm = settings.autoNormalizeGain
        info.targetSampleRate = targetSR
        loadedInfo = info // `rebuildKernel` fills in the gain, also when another change overtakes this one
        sourceLeftIR = left
        sourceRightIR = rightChannel
        sourceSampleRate = max(8_000, sampleRate)
        settings.impulseFilePath = filePath
        settings.impulseDisplayName = displayName
        settings.sourceSampleRateHz = Int(clamped: sampleRate.rounded())
        settings.sourceChannelCount = right == nil ? 1 : 2
        settings.sourceFrameCount = left.count
        newestBuild &+= 1
        let build = newestBuild
        os_unfair_lock_unlock(&lock)

        let normGain = rebuildKernel(
            sourceLeft: left,
            sourceRight: rightChannel,
            sourceSampleRate: max(8_000, sampleRate),
            targetSampleRate: targetSR,
            autoNormalize: autoNorm,
            build: build
        )

        info.normalizationGainLinear = normGain
        return info
    }

    @discardableResult
    private func rebuildKernel(
        sourceLeft: [Float],
        sourceRight: [Float],
        sourceSampleRate: Double,
        targetSampleRate: Double,
        autoNormalize: Bool,
        build: UInt64
    ) -> Float {
        var resampledL = Self.resample(sourceLeft, from: sourceSampleRate, to: targetSampleRate)
        var resampledR = Self.resample(sourceRight, from: sourceSampleRate, to: targetSampleRate)

        let start = Self.firstFrameToKeep(resampledL, resampledR)
        if resampledL.count > Self.maxImpulseFrames {
            resampledL = Array(resampledL[start...].prefix(Self.maxImpulseFrames))
            resampledR = Array(resampledR[start...].prefix(Self.maxImpulseFrames))
        }

        // Preserve energy across sample-rate changes (`h_new = h_old * (srcSR / dstSR)`)
        let srGain = Float(sourceSampleRate / max(8_000, targetSampleRate))
        if abs(srGain - 1.0) > 1e-4 {
            for i in 0..<resampledL.count {
                resampledL[i] *= srGain
                resampledR[i] *= srGain
            }
        }

        // Auto-normalize on the impulse as supplied. Measuring the resampled copy would make the same file play at a
        // different level for 44.1 and 96 kHz music.
        var normGain: Float = 1.0
        if autoNormalize {
            var energyL: Float = 0
            var energyR: Float = 0
            vDSP_svesq(sourceLeft, 1, &energyL, vDSP_Length(sourceLeft.count))
            vDSP_svesq(sourceRight, 1, &energyR, vDSP_Length(sourceRight.count))
            let maxL2 = sqrt(max(energyL, energyR))
            if maxL2 > 1.0001 {
                normGain = 1.0 / maxL2
                for i in resampledL.indices {
                    resampledL[i] *= normGain
                    resampledR[i] *= normGain
                }
            }
        }

        let compiled = CompiledKernel(
            leftIR: resampledL,
            rightIR: resampledR,
            lead: max(0, Self.resampleLead(from: sourceSampleRate, to: targetSampleRate) - start),
            startsEngaged: false
        )
        os_unfair_lock_lock(&lock)
        guard build == newestBuild, build != installedBuild else {
            os_unfair_lock_unlock(&lock)
            return normGain
        }
        installedBuild = build
        // Keep the old kernel alive past the unlock, so its buffers are never freed while the audio thread waits.
        let previous = (kernel, nextKernel, finishedKernel)
        finishedKernel = nil
        if kernel != nil, kernelSampleRate == targetSampleRate, isAudioThreadEngaged {
            nextKernel = compiled
        } else {
            kernel = compiled
            nextKernel = nil
        }
        kernelSampleRate = targetSampleRate
        // Switching the normalization or the music's sample rate changes both for a file that is already loaded.
        loadedInfo?.normalizationGainLinear = normGain
        loadedInfo?.targetSampleRate = targetSampleRate
        updateActiveFlagLocked()
        os_unfair_lock_unlock(&lock)
        withExtendedLifetime(previous) {}
        return normGain
    }

    /// Where an impulse longer than `maxImpulseFrames` begins to be used. A linear-phase filter has its peak in the middle;
    /// cutting only its end would cut the peak off at high sample rates, and hardly any music would be left.
    private static func firstFrameToKeep(_ left: [Float], _ right: [Float]) -> Int {
        guard left.count > maxImpulseFrames else { return 0 }
        var peak: Float = 0
        var peakFrame = 0
        for frame in left.indices {
            let level = max(abs(left[frame]), abs(right[frame]))
            if level > peak { (peak, peakFrame) = (level, frame) }
        }
        return min(left.count - maxImpulseFrames, max(0, peakFrame - maxImpulseFrames / 2))
    }

    private func updateActiveFlagLocked() {
        let active = !isProtectedBypassed && settings.isEffectivelyActive && kernel != nil
        if !active, activeFlag.load(ordering: .acquiring), kernel != nil {
            fadingOutFlag.store(true, ordering: .releasing)
        }
        activeFlag.store(active, ordering: .releasing)
    }

    /// Real-time audio-thread stereo processing. Zero heap allocations; non-blocking trylock.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0, isAudioThreadEngaged else { return }
        // Others hold the lock only to read or swap a value. A block let through without the correction would click.
        var attempts = 0
        while !os_unfair_lock_trylock(&lock) {
            attempts += 1
            guard attempts < 2_000 else { return }
        }
        defer { os_unfair_lock_unlock(&lock) }

        guard !isProtectedBypassed, var kernel = self.kernel else {
            fadingOutFlag.store(false, ordering: .releasing)
            return
        }

        if pendingResetFlag.exchange(false, ordering: .acquiringAndReleasing) {
            if let next = nextKernel, finishedKernel == nil {
                finishedKernel = kernel
                self.kernel = next
                kernel = next
                nextKernel = nil
            }
            kernel.resetState(engaged: activeFlag.load(ordering: .acquiring))
        }

        let isStillProcessing = kernel.process(
            left: left,
            right: right,
            frameCount: frameCount,
            wet: cachedWet,
            outputGain: cachedOutputGainLinear,
            isEngaged: settings.isEffectivelyActive && nextKernel == nil
        )
        if !isStillProcessing, let next = nextKernel, finishedKernel == nil {
            finishedKernel = kernel
            self.kernel = next
            nextKernel = nil
        }
        if !isStillProcessing || settings.isEffectivelyActive {
            fadingOutFlag.store(false, ordering: .releasing)
        }
    }

    /// Silence put before and after an impulse while it is converted, for its ringing: at least 64 samples of the slower rate,
    /// and so many that the impulse still begins on a whole frame. Half a frame off, mixing with the dry signal took up to
    /// 1 dB off the treble.
    static func resamplePadding(from sourceRate: Double, to targetRate: Double) -> Int {
        var (divisor, rest) = (max(1, Int(sourceRate.rounded())), max(1, Int(targetRate.rounded())))
        let source = divisor
        while rest > 0 { (divisor, rest) = (rest, divisor % rest) }
        let wholeStep = source / divisor
        let least = Int((64 * max(1, sourceRate / targetRate)).rounded(.up))
        let padding = (least + wholeStep - 1) / wholeStep * wholeStep
        return padding <= 2_560 ? padding : least // an odd rate such as 44,056 Hz
    }

    /// Frames a converted impulse starts later than the original: the part of its ringing before sample 0 that is kept.
    static func resampleLead(from sourceRate: Double, to targetRate: Double) -> Int {
        guard abs(sourceRate - targetRate) > 1.0 else { return 0 }
        return Int((Double(resamplePadding(from: sourceRate, to: targetRate)) * targetRate / sourceRate).rounded())
    }

    /// Converts an impulse response to the playback rate with the same mastering-grade converter used for music.
    /// Runs off the audio thread, when a file is loaded or the output rate changes.
    ///
    /// A band-limited copy of an impulse at sample 0 also rings before sample 0. Cutting that off cost up to 4 dB when a
    /// 44.1 kHz filter met hi-res music, and keeping only 32 frames still 0.5 dB at 192 kHz, so the first `resampleLead`
    /// frames of the result hold all of it.
    static func resample(_ original: [Float], from sourceRate: Double, to targetRate: Double) -> [Float] {
        guard !original.isEmpty, abs(sourceRate - targetRate) > 1.0 else { return original }
        let silence = [Float](repeating: 0, count: resamplePadding(from: sourceRate, to: targetRate))
        let samples = silence + original + silence
        let outputCount = max(1, Int((Double(samples.count) * targetRate / sourceRate).rounded()))
        guard let inputFormat = AVAudioFormat(standardFormatWithSampleRate: sourceRate, channels: 1),
              let outputFormat = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 1),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(outputCount)) else {
            return original
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        input.frameLength = AVAudioFrameCount(samples.count)
        input.floatChannelData![0].update(from: samples, count: samples.count)

        var isConsumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if isConsumed {
                status.pointee = .endOfStream
                return nil
            }
            isConsumed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, output.frameLength > 0 else { return original }
        let converted = UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
        return Array(converted)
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
