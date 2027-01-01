import Foundation
import Accelerate
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Spectrogram Render Configuration

public enum SpectrogramPalette: String, Codable, CaseIterable, Sendable, Hashable {
    /// Magma / warm amber heat ramp on deep obsidian background (default).
    case magmaObsidian
    /// High-contrast monochrome ink ramp (Studio Mono / Braun Paper).
    case grayscaleInk
}

public enum SpectrogramFrequencyScale: String, Codable, CaseIterable, Sendable, Hashable {
    case linear
    case logarithmic
}

public enum SpectrogramChannelMode: String, Codable, CaseIterable, Sendable, Hashable {
    case mid
    case left
    case right
}

public struct SpectrogramRenderOptions: Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var fftSize: Int
    public var palette: SpectrogramPalette
    public var frequencyScale: SpectrogramFrequencyScale
    public var channelMode: SpectrogramChannelMode
    public var minDb: Float
    public var maxDb: Float
    public var drawLegendText: Bool
    public var drawOverlayLabels: Bool

    public init(
        width: Int = 880,
        height: Int = 440,
        fftSize: Int = 4096,
        palette: SpectrogramPalette = .grayscaleInk,
        frequencyScale: SpectrogramFrequencyScale = .linear,
        channelMode: SpectrogramChannelMode = .mid,
        minDb: Float = -120.0,
        maxDb: Float = 0.0,
        drawLegendText: Bool = true,
        drawOverlayLabels: Bool = true
    ) {
        self.width = max(240, width)
        self.height = max(160, height)
        let clampedFFT = [2048, 4096, 8192].contains(fftSize) ? fftSize : 4096
        self.fftSize = clampedFFT
        self.palette = palette
        self.frequencyScale = frequencyScale
        self.channelMode = channelMode
        self.minDb = minDb
        self.maxDb = maxDb
        self.drawLegendText = drawLegendText
        self.drawOverlayLabels = drawOverlayLabels
    }
}

// MARK: - Spectral Integrity Analysis Result

public struct SpectralAnalysisResult: @unchecked Sendable {
    public let verdict: SpectralVerdict
    public let confidence: Double
    public let effectiveCutoffHz: Double
    public let nyquistHz: Double
    public let sampleRateHz: Double
    public let bitDepth: Int
    public let format: AudioFormat
    public let ultrasonicEnergyDb: Double?
    public let cutoffCliffDropDb: Double
    public let framesAnalyzed: Int
    /// Plain-language sentence suitable for UI display and VoiceOver accessibility labels.
    public let summarySentence: String
    /// Crisp rendered spectrogram image with frequency axis ticks, Nyquist line, and detected cutoff line.
    public let spectrogramImage: CGImage?
    /// Cached STFT magnitude frames in dB so palette/scale toggles recolor instantly without re-running FFT.
    public let cachedFramesDb: [[Float]]
    /// Options used to render `spectrogramImage`.
    public let renderedOptions: SpectrogramRenderOptions
    /// Where each part of the picture comes from in the track, in seconds. Long tracks are sampled in several excerpts,
    /// drawn side by side at equal width. Empty when the picture covers the whole track.
    public let columnTimeRanges: [ClosedRange<Double>]

    public init(
        verdict: SpectralVerdict,
        confidence: Double,
        effectiveCutoffHz: Double,
        nyquistHz: Double,
        sampleRateHz: Double,
        bitDepth: Int,
        format: AudioFormat,
        ultrasonicEnergyDb: Double?,
        cutoffCliffDropDb: Double,
        framesAnalyzed: Int,
        summarySentence: String,
        spectrogramImage: CGImage?,
        cachedFramesDb: [[Float]] = [],
        renderedOptions: SpectrogramRenderOptions = SpectrogramRenderOptions(),
        columnTimeRanges: [ClosedRange<Double>] = []
    ) {
        self.verdict = verdict
        self.confidence = confidence
        self.effectiveCutoffHz = effectiveCutoffHz
        self.nyquistHz = nyquistHz
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.format = format
        self.ultrasonicEnergyDb = ultrasonicEnergyDb
        self.cutoffCliffDropDb = cutoffCliffDropDb
        self.framesAnalyzed = framesAnalyzed
        self.summarySentence = summarySentence
        self.spectrogramImage = spectrogramImage
        self.cachedFramesDb = cachedFramesDb
        self.renderedOptions = renderedOptions
        self.columnTimeRanges = columnTimeRanges
    }
}

// MARK: - Spectral Integrity Analyzer & Spectrogram Renderer

/// Native Apple `Accelerate` (`vDSP`) real-FFT STFT spectral integrity analyzer and CoreGraphics
/// magma/amber-on-obsidian spectrogram renderer.
///
/// Detects:
/// - `verifiedHiRes`: sample rate > 48 kHz with genuine sustained ultrasonic energy above 22.5 kHz
/// - `verifiedLossless`: 44.1 / 48 kHz lossless reaching near Nyquist without a lossy brickwall shelf
/// - `upsampled44to48`: 44.1 kHz -> 48 kHz upsampling (sharp spectral cliff right at 22.05 kHz inside a 48 kHz stream)
/// - `fakeHiRes`: 88.2 / 96 / 192 kHz file whose genuine spectral energy drops off below ~22.5 kHz
/// - `fakeLossless`: lossless container showing a lossy MP3/AAC brickwall cutoff (~16 / 18 / 19.5 / 20.5 kHz) or spectral holes
/// - `lossy`: inherently lossy codec
public final class SpectralIntegrityAnalyzer: Sendable {

    public init() {}

    // MARK: - File / Track Entry Points

    /// Analyzes a `Track` asynchronously across multi-point samples and optionally renders its spectrogram.
    public func analyze(
        track: Track,
        renderSpectrogram: Bool = true,
        options: SpectrogramRenderOptions = SpectrogramRenderOptions()
    ) async throws -> SpectralAnalysisResult {
        let url = URL(fileURLWithPath: track.filePath)
        let format = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        return try await analyze(
            url: url,
            format: format,
            startSeconds: track.cueStartSeconds,
            endSeconds: track.cueEndSeconds,
            renderSpectrogram: renderSpectrogram,
            options: options
        )
    }

    /// Analyzes an audio file URL using `AudioDecoderFactory` across multi-point segments.
    public func analyze(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        renderSpectrogram: Bool = true,
        options: SpectrogramRenderOptions = SpectrogramRenderOptions()
    ) async throws -> SpectralAnalysisResult {
        try await Task.detached(priority: .utility) {
            try Self.analyzeFileSync(
                url: url,
                format: format,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                renderSpectrogram: renderSpectrogram,
                options: options
            )
        }.value
    }

    /// Directly analyzes interleaved Float32 PCM samples (ideal for real-time streams and deterministic testing).
    public func analyzePCM(
        interleavedSamples: [Float],
        channels: Int,
        sampleRate: Double,
        format: AudioFormat = .flac,
        bitDepth: Int = 24,
        renderSpectrogram: Bool = true,
        options: SpectrogramRenderOptions = SpectrogramRenderOptions()
    ) -> SpectralAnalysisResult {
        let mono = Self.extractMonoChannel(interleaved: interleavedSamples, channels: max(1, channels), mode: options.channelMode)
        return Self.analyzeMonoSamples(
            monoSamples: mono,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            format: format,
            renderSpectrogram: renderSpectrogram,
            options: options
        )
    }

    /// Encodes a spectrogram `CGImage` to PNG `Data` via ImageIO.
    public static func pngData(from image: CGImage, description: String? = nil) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        var props: [CFString: Any] = [:]
        if let description {
            props[kCGImagePropertyPNGDictionary] = [
                kCGImagePropertyPNGDescription: description,
                kCGImagePropertyPNGSoftware: "SonoKeep"
            ]
        }
        CGImageDestinationAddImage(dest, image, props.isEmpty ? nil : (props as CFDictionary))
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    // MARK: - Multi-Point File Decoding

    private static func analyzeFileSync(
        url: URL,
        format: AudioFormat?,
        startSeconds: Double?,
        endSeconds: Double?,
        renderSpectrogram: Bool,
        options: SpectrogramRenderOptions
    ) throws -> SpectralAnalysisResult {
        let resolvedFormat = format ?? AudioFormat.from(fileExtension: url.pathExtension)
        let decoder = try AudioDecoderFactory.open(
            url: url,
            format: resolvedFormat,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            preferDoP: false,
            decimationFactor: .factor32
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let sampleRate = max(8_000.0, fmt.sampleRate)
        let channels = max(1, fmt.channels)
        let totalFrames = fmt.totalFrames
        let fftSize = options.fftSize

        // Sample up to 7 evenly spaced segments across the track (~220k–360k mono frames max)
        let segmentCount = 7
        let framesPerSegment = max(fftSize * 8, Int(min(sampleRate * 1.6, 65_536)))
        var collectedMono: [Float] = []
        var columnTimeRanges: [ClosedRange<Double>] = []

        if totalFrames > Int64(framesPerSegment * (segmentCount + 1)) {
            collectedMono.reserveCapacity(framesPerSegment * segmentCount)
            let fractions: [Double] = [0.08, 0.22, 0.36, 0.50, 0.64, 0.78, 0.90]
            var buffer = [Float](repeating: 0, count: framesPerSegment * channels)

            for frac in fractions {
                try Task.checkCancellation()
                let targetFrame = max(0, min(totalFrames - Int64(framesPerSegment), Int64(Double(totalFrames) * frac)))
                try decoder.seek(toFrame: targetFrame)

                var segmentRead = 0
                while segmentRead < framesPerSegment {
                    let remaining = framesPerSegment - segmentRead
                    let read = try buffer.withUnsafeMutableBufferPointer { ptr -> Int in
                        try decoder.readFrames(into: ptr.baseAddress!.advanced(by: segmentRead * channels), maxFrames: remaining)
                    }
                    guard read > 0 else { break }
                    segmentRead += read
                }
                if segmentRead > 0 {
                    let start = Double(targetFrame) / sampleRate
                    columnTimeRanges.append(start...(start + Double(segmentRead) / sampleRate))
                    appendMonoChannel(from: buffer, frameCount: segmentRead, channels: channels, mode: options.channelMode, into: &collectedMono)
                }
            }
        } else {
            // Short file or unknown total frame count: read sequentially up to a generous cap (~600k frames)
            let maxFramesToRead = max(fftSize * 48, Int(min(sampleRate * 14.0, 600_000)))
            let chunkFrames = 8192
            var chunk = [Float](repeating: 0, count: chunkFrames * channels)
            var totalRead = 0
            collectedMono.reserveCapacity(min(maxFramesToRead, Int(max(0, totalFrames))))

            while totalRead < maxFramesToRead {
                try Task.checkCancellation()
                let want = min(chunkFrames, maxFramesToRead - totalRead)
                let read = try chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                    try decoder.readFrames(into: ptr.baseAddress!, maxFrames: want)
                }
                guard read > 0 else { break }
                appendMonoChannel(from: chunk, frameCount: read, channels: channels, mode: options.channelMode, into: &collectedMono)
                totalRead += read
            }
            if totalFrames <= 0 || Int64(totalRead) < totalFrames {
                columnTimeRanges = [0...(Double(totalRead) / sampleRate)]
            }
        }

        return analyzeMonoSamples(
            monoSamples: collectedMono,
            sampleRate: sampleRate,
            bitDepth: fmt.bitDepth,
            format: resolvedFormat,
            renderSpectrogram: renderSpectrogram,
            options: options,
            columnTimeRanges: columnTimeRanges
        )
    }

    // MARK: - Core STFT Spectral Analysis (vDSP)

    private static func analyzeMonoSamples(
        monoSamples: [Float],
        sampleRate: Double,
        bitDepth: Int,
        format: AudioFormat,
        renderSpectrogram: Bool,
        options: SpectrogramRenderOptions,
        columnTimeRanges: [ClosedRange<Double>] = []
    ) -> SpectralAnalysisResult {
        let nyquist = sampleRate * 0.5
        let fftSize = options.fftSize
        let halfN = fftSize / 2
        let binCount = halfN + 1
        let binHz = sampleRate / Double(fftSize)

        guard monoSamples.count >= fftSize else {
            let summary = String(localized: "Insufficient audio frames to perform spectral analysis.")
            return SpectralAnalysisResult(
                verdict: format.isLossless ? .inconclusive : .lossy,
                confidence: 0.25,
                effectiveCutoffHz: 0,
                nyquistHz: nyquist,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                format: format,
                ultrasonicEnergyDb: nil,
                cutoffCliffDropDb: 0,
                framesAnalyzed: 0,
                summarySentence: summary,
                spectrogramImage: renderSpectrogram ? renderEmptySpectrogram(nyquistHz: nyquist, options: options) : nil
            )
        }

        // Compute Hann-windowed STFT via vDSP_fft_zrip
        let maxFrames = 320
        let naturalHop = fftSize / 2
        let availableFrames = max(1, (monoSamples.count - fftSize) / naturalHop + 1)
        let strideFrames = max(1, availableFrames / maxFrames)
        let hopSize = naturalHop * strideFrames

        let log2n = vDSP_Length(round(log2(Double(fftSize))))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SpectralAnalysisResult(
                verdict: .inconclusive,
                confidence: 0.0,
                effectiveCutoffHz: 0,
                nyquistHz: nyquist,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                format: format,
                ultrasonicEnergyDb: nil,
                cutoffCliffDropDb: 0,
                framesAnalyzed: 0,
                summarySentence: String(localized: "Unable to initialize FFT engine."),
                spectrogramImage: nil
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        // Normalization: for a full-scale sine wave (amplitude 1.0) with Hann window,
        // vDSP_fft_zrip magnitude squared peaks at (fftSize / 2)^2.
        let normFactor = Float(fftSize) * 0.5
        let invNormSq: Float = 1.0 / (normFactor * normFactor)
        let floorDb: Float = -120.0

        var windowed = [Float](repeating: 0, count: fftSize)
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)

        var allFramesDb: [[Float]] = []
        var activeFramesDb: [[Float]] = []
        allFramesDb.reserveCapacity(min(availableFrames, maxFrames + 8))

        var offset = 0
        while offset + fftSize <= monoSamples.count {
            monoSamples.withUnsafeBufferPointer { srcPtr in
                let frameStart = srcPtr.baseAddress!.advanced(by: offset)
                vDSP_vmul(frameStart, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }

            // Pack real samples into split complex (even -> real, odd -> imag)
            realBuf.withUnsafeMutableBufferPointer { rPtr in
                imagBuf.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    windowed.withUnsafeBufferPointer { wPtr in
                        wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magSq, 1, vDSP_Length(halfN))
                }
            }

            var frameDb = [Float](repeating: floorDb, count: binCount)
            // DC bin is packed in realBuf[0], Nyquist bin is packed in imagBuf[0]
            let dcPower = (realBuf[0] * realBuf[0]) * invNormSq * 0.25
            let nyqPower = (imagBuf[0] * imagBuf[0]) * invNormSq * 0.25
            frameDb[0] = dcPower > 1e-12 ? max(floorDb, 10.0 * log10f(dcPower)) : floorDb
            frameDb[halfN] = nyqPower > 1e-12 ? max(floorDb, 10.0 * log10f(nyqPower)) : floorDb

            var frameMaxDb: Float = floorDb
            for k in 1..<halfN {
                let p = magSq[k] * invNormSq
                let db = p > 1e-12 ? max(floorDb, 10.0 * log10f(p)) : floorDb
                frameDb[k] = db
                if db > frameMaxDb { frameMaxDb = db }
            }

            allFramesDb.append(frameDb)
            if frameMaxDb > -78.0 {
                activeFramesDb.append(frameDb)
            }
            offset += hopSize
        }

        let framesAnalyzed = activeFramesDb.count
        guard framesAnalyzed > 0 else {
            let verdict: SpectralVerdict = format.isLossless ? .inconclusive : .lossy
            let summary = String(localized: "Track contains near-silent audio across sampled segments; spectral ceiling is inconclusive.")
            let img = renderSpectrogram ? renderSpectrogramImage(
                framesDb: allFramesDb,
                nyquistHz: nyquist,
                effectiveCutoffHz: 0,
                verdict: verdict,
                options: options
            ) : nil
            return SpectralAnalysisResult(
                verdict: verdict,
                confidence: 0.2,
                effectiveCutoffHz: 0,
                nyquistHz: nyquist,
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                format: format,
                ultrasonicEnergyDb: nil,
                cutoffCliffDropDb: 0,
                framesAnalyzed: 0,
                summarySentence: summary,
                spectrogramImage: img
            )
        }

        // Compute per-bin 90th-percentile and 50th-percentile (median) dB envelopes across active frames
        var p90Db = [Double](repeating: -120.0, count: binCount)
        var medianDb = [Double](repeating: -120.0, count: binCount)
        var colScratch = [Float](repeating: 0, count: framesAnalyzed)
        let p90Idx = min(framesAnalyzed - 1, max(0, Int(Double(framesAnalyzed - 1) * 0.90)))
        let medIdx = framesAnalyzed / 2

        for k in 0..<binCount {
            for t in 0..<framesAnalyzed {
                colScratch[t] = activeFramesDb[t][k]
            }
            colScratch.sort()
            p90Db[k] = Double(colScratch[p90Idx])
            medianDb[k] = Double(colScratch[medIdx])
        }

        // Helper band metrics
        func binRange(lowHz: Double, highHz: Double) -> Range<Int> {
            let lo = max(1, min(binCount - 1, Int(floor(lowHz / binHz))))
            let hi = max(lo + 1, min(binCount, Int(ceil(highHz / binHz))))
            return lo..<hi
        }

        func bandMean(_ curve: [Double], lowHz: Double, highHz: Double) -> Double {
            guard highHz > lowHz, lowHz < nyquist else { return -120.0 }
            let range = binRange(lowHz: lowHz, highHz: min(highHz, nyquist))
            var sum = 0.0
            for k in range { sum += curve[k] }
            return sum / Double(range.count)
        }

        func bandPeak(_ curve: [Double], lowHz: Double, highHz: Double) -> Double {
            guard highHz > lowHz, lowHz < nyquist else { return -120.0 }
            let range = binRange(lowHz: lowHz, highHz: min(highHz, nyquist))
            var peak = -120.0
            for k in range { if curve[k] > peak { peak = curve[k] } }
            return peak
        }

        // Compute reference level in core audible band (150 Hz .. min(14 kHz, 0.65 * nyquist))
        let refUpperHz = min(14_000.0, nyquist * 0.65)
        let refRange = binRange(lowHz: 150.0, highHz: refUpperHz)
        let refBinsSorted = Array(p90Db[refRange]).sorted()
        let top10Start = max(0, Int(Double(refBinsSorted.count) * 0.90))
        let broadbandRefDb = refBinsSorted[top10Start...].reduce(0.0, +) / Double(max(1, refBinsSorted.count - top10Start))
        let peakRefDb = refBinsSorted.last ?? -120.0
        let refDb = max(broadbandRefDb, peakRefDb - 18.0)

        // Effective cutoff estimation using 250 Hz slices from 1 kHz to nyquist - 100 Hz
        let sliceWidthHz = 250.0
        let activeBroadbandThresh = max(-86.0, refDb - 52.0)
        let activeToneThresh = max(-76.0, peakRefDb - 48.0)

        struct SliceMetric {
            let lowHz: Double
            let highHz: Double
            let meanP90: Double
            let peakP90: Double
            let peakMedian: Double
            let isActive: Bool
        }

        var slices: [SliceMetric] = []
        var f = 1_000.0
        while f + sliceWidthHz <= nyquist - 50.0 {
            let hi = f + sliceWidthHz
            let mP90 = bandMean(p90Db, lowHz: f, highHz: hi)
            let pkP90 = bandPeak(p90Db, lowHz: f, highHz: hi)
            let pkMed = bandPeak(medianDb, lowHz: f, highHz: hi)
            let active = (mP90 >= activeBroadbandThresh) || (pkP90 >= activeToneThresh && pkMed >= activeToneThresh - 8.0)
            slices.append(SliceMetric(lowHz: f, highHz: hi, meanP90: mP90, peakP90: pkP90, peakMedian: pkMed, isActive: active))
            f += sliceWidthHz
        }

        // Highest active frequency slice -> initial effective cutoff
        var effectiveCutoffHz: Double = 0
        if let lastActive = slices.last(where: \.isActive) {
            // Refine cutoff to exact highest active bin within the top active slice
            let range = binRange(lowHz: lastActive.lowHz, highHz: min(nyquist, lastActive.highHz + 200.0))
            var highestBin = range.lowerBound
            for k in range {
                if p90Db[k] >= activeBroadbandThresh || (p90Db[k] >= activeToneThresh && medianDb[k] >= activeToneThresh - 8.0) {
                    highestBin = k
                }
            }
            effectiveCutoffHz = min(nyquist, Double(highestBin) * binHz)
        }

        // Measure sharpest brickwall cliff drop around the detected cutoff
        var cutoffCliffDropDb: Double = 0.0
        if effectiveCutoffHz >= 6_000.0 && effectiveCutoffHz <= nyquist - 600.0 {
            let preBand = bandMean(p90Db, lowHz: max(2_000.0, effectiveCutoffHz - 1_500.0), highHz: max(2_500.0, effectiveCutoffHz - 200.0))
            let postBand = bandMean(p90Db, lowHz: min(nyquist - 200.0, effectiveCutoffHz + 250.0), highHz: min(nyquist - 50.0, effectiveCutoffHz + 2_000.0))
            let prePeak = bandPeak(p90Db, lowHz: max(2_000.0, effectiveCutoffHz - 1_500.0), highHz: max(2_500.0, effectiveCutoffHz - 150.0))
            let postPeak = bandPeak(p90Db, lowHz: min(nyquist - 200.0, effectiveCutoffHz + 250.0), highHz: min(nyquist - 50.0, effectiveCutoffHz + 2_000.0))
            cutoffCliffDropDb = max(preBand - postBand, prePeak - postPeak)
        }

        // Ultrasonic energy check (for sampleRate > 48 kHz)
        var ultrasonicEnergyDb: Double? = nil
        if sampleRate > 48_000.0 {
            let ultraHi = min(nyquist - 250.0, 48_000.0)
            let ultraMean = bandMean(p90Db, lowHz: 22_500.0, highHz: ultraHi)
            let ultraMedianPeak = bandPeak(medianDb, lowHz: 22_500.0, highHz: ultraHi)
            let ultraP90Peak = bandPeak(p90Db, lowHz: 22_500.0, highHz: ultraHi)
            // Sustained ultrasonic energy requires either broadband energy OR a persistent ultrasonic component
            let sustainedToneDb = min(ultraP90Peak, ultraMedianPeak + 4.0)
            ultrasonicEnergyDb = max(ultraMean, sustainedToneDb)
        }

        // Spectral hole detection in 15.5 kHz – 20.5 kHz (characteristic of low/mid-bitrate MP3/AAC)
        let hasSpectralHoles = detectSpectralHoles(
            activeFramesDb: activeFramesDb,
            binHz: binHz,
            nyquist: nyquist,
            refDb: refDb
        )

        // Classify verdict
        var verdict: SpectralVerdict
        var confidence: Double

        if !format.isLossless && format != .unknown {
            verdict = .lossy
            confidence = 0.98
        } else if sampleRate > 48_000.0 {
            // Hi-Res container (88.2 / 96 / 176.4 / 192 kHz)
            let ultraThresh = max(-80.0, min(refDb - 52.0, peakRefDb - 48.0))
            let ultraDb = ultrasonicEnergyDb ?? -120.0
            let hasGenuineUltrasonic = (ultraDb >= ultraThresh) && (effectiveCutoffHz >= 22_500.0)

            // A resampler leaves a wall near the old file's limit with nothing above it. Music and microphones fade gradually.
            var steepestDrop = 0.0
            var wallHz = 0.0
            for hz in stride(from: 14_000.0, through: 24_500.0, by: 100.0) {
                let drop = bandMean(p90Db, lowHz: hz - 1_200, highHz: hz - 200)
                    - bandMean(p90Db, lowHz: hz + 800, highHz: hz + 2_000)
                if drop > steepestDrop { (steepestDrop, wallHz) = (drop, hz) }
            }
            let silentAboveWall = bandPeak(p90Db, lowHz: 27_000, highHz: nyquist - 250) < activeToneThresh - 8.0

            if steepestDrop >= (wallHz < 20_000 ? 24.0 : 20.0) && silentAboveWall {
                verdict = .fakeHiRes
                cutoffCliffDropDb = max(cutoffCliffDropDb, steepestDrop)
                confidence = min(0.99, 0.82 + min(0.17, (steepestDrop - 20.0) / 100.0))
            } else if hasGenuineUltrasonic {
                verdict = .verifiedHiRes
                let margin = max(0.0, ultraDb - ultraThresh)
                confidence = min(0.99, 0.80 + min(0.19, margin / 60.0))
            } else {
                // Nothing up there, but no wall either: quiet and acoustic hi-res recordings look like this.
                verdict = .inconclusive
                confidence = 0.5
            }
        } else if sampleRate > 46_000.0 {
            // 48 kHz lossless stream (Nyquist = 24 kHz):
            // Check 44.1 -> 48 kHz upsampling cliff right at 22.05 kHz vs lower lossy brickwall vs genuine 48k lossless.
            let pre22kMean = bandMean(p90Db, lowHz: 19_500.0, highHz: 21_750.0)
            let pre22kPeak = bandPeak(p90Db, lowHz: 19_500.0, highHz: 21_850.0)
            let post22kMean = bandMean(p90Db, lowHz: 22_250.0, highHz: min(nyquist - 100.0, 23_800.0))
            let post22kPeak = bandPeak(p90Db, lowHz: 22_250.0, highHz: min(nyquist - 100.0, 23_800.0))
            let cliff22k = max(pre22kMean - post22kMean, pre22kPeak - post22kPeak)

            let pre22kActive = (pre22kMean >= activeBroadbandThresh) || (pre22kPeak >= activeToneThresh)
            let post22kDead = (post22kMean < activeBroadbandThresh - 8.0) && (post22kPeak < activeToneThresh - 8.0)

            if pre22kActive && post22kDead && cliff22k >= 16.0 && effectiveCutoffHz >= 21_000.0 && effectiveCutoffHz <= 22_350.0 {
                verdict = .upsampled44to48
                cutoffCliffDropDb = max(cutoffCliffDropDb, cliff22k)
                confidence = min(0.99, 0.82 + min(0.17, (cliff22k - 16.0) / 50.0))
            } else if effectiveCutoffHz > 4_000.0 && effectiveCutoffHz <= 20_800.0 && cutoffCliffDropDb >= 16.0 && post22kDead {
                verdict = .fakeLossless
                confidence = min(0.98, 0.80 + min(0.18, max(0.0, cutoffCliffDropDb - 14.0) / 50.0))
            } else if hasSpectralHoles {
                verdict = .fakeLossless
                confidence = 0.80
            } else if effectiveCutoffHz >= 22_200.0 {
                verdict = .verifiedLossless
                confidence = 0.94
            } else if effectiveCutoffHz >= 14_000.0 && cutoffCliffDropDb < 14.0 {
                // Gentle natural acoustic roll-off
                verdict = .verifiedLossless
                confidence = 0.78
            } else {
                verdict = .inconclusive
                confidence = 0.45
            }
        } else {
            // 44.1 kHz (or lower) lossless stream (Nyquist = 22.05 kHz)
            let upperDead = bandMean(p90Db, lowHz: min(nyquist - 1_200.0, max(16_400.0, effectiveCutoffHz + 400.0)), highHz: nyquist - 200.0) < activeBroadbandThresh - 10.0

            if effectiveCutoffHz > 4_000.0 && effectiveCutoffHz <= 20_800.0 && cutoffCliffDropDb >= 16.0 && upperDead {
                verdict = .fakeLossless
                confidence = min(0.99, 0.82 + min(0.17, (cutoffCliffDropDb - 16.0) / 50.0))
            } else if hasSpectralHoles {
                verdict = .fakeLossless
                confidence = 0.82
            } else if effectiveCutoffHz >= 20_600.0 {
                verdict = .verifiedLossless
                confidence = 0.95
            } else if cutoffCliffDropDb < 14.0 && effectiveCutoffHz >= 12_000.0 {
                verdict = .verifiedLossless
                confidence = 0.76
            } else {
                verdict = .inconclusive
                confidence = 0.45
            }
        }

        // A wall alone accuses only where MP3 and AAC at 128 to 192 kbps put it. Honest files have walls elsewhere:
        // radio at 15 kHz, 32 kHz tapes, restored old records, early digital masters near 20 kHz. And because a wall can
        // be honest anywhere, it never counts as more than a moderate sign.
        var hasUnexplainedWall = false
        if verdict == .fakeLossless, !hasSpectralHoles {
            hasUnexplainedWall = !(15_750.0...19_000.0).contains(effectiveCutoffHz)
            confidence = hasUnexplainedWall ? 0.45 : min(confidence, 0.80)
            if hasUnexplainedWall { verdict = .inconclusive }
        }

        let summarySentence = buildSummarySentence(
            verdict: verdict,
            confidence: confidence,
            effectiveCutoffHz: effectiveCutoffHz,
            nyquistHz: nyquist,
            sampleRateHz: sampleRate,
            format: format,
            hasWall: hasUnexplainedWall || cutoffCliffDropDb >= 16.0,
            hasUnexplainedWall: hasUnexplainedWall
        )

        // Apple's normalized Hann window reads a full-scale tone as +4.26 dB. The limits above are set for that scale;
        // the picture and the level under the pointer show dBFS.
        let windowGainDb: Float = 4.26
        let shownFramesDb = allFramesDb.map { frame in frame.map { max(floorDb, $0 - windowGainDb) } }

        let image: CGImage? = renderSpectrogram
            ? renderSpectrogramImage(
                framesDb: shownFramesDb,
                nyquistHz: nyquist,
                effectiveCutoffHz: effectiveCutoffHz,
                verdict: verdict,
                options: options
            )
            : nil

        return SpectralAnalysisResult(
            verdict: verdict,
            confidence: (confidence * 1000.0).rounded() / 1000.0,
            effectiveCutoffHz: effectiveCutoffHz.rounded(),
            nyquistHz: nyquist,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            format: format,
            ultrasonicEnergyDb: ultrasonicEnergyDb,
            cutoffCliffDropDb: (cutoffCliffDropDb * 10.0).rounded() / 10.0,
            framesAnalyzed: framesAnalyzed,
            summarySentence: summarySentence,
            spectrogramImage: image,
            cachedFramesDb: shownFramesDb,
            renderedOptions: options,
            columnTimeRanges: columnTimeRanges
        )
    }

    /// Re-renders a spectrogram image from an existing `SpectralAnalysisResult`'s cached dB frames
    /// without re-decoding audio or re-running FFT (instant Grayscale / Magma / Linear / Log toggle).
    public static func rerenderSpectrogram(
        from result: SpectralAnalysisResult,
        options: SpectrogramRenderOptions
    ) -> SpectralAnalysisResult {
        let image = renderSpectrogramImage(
            framesDb: result.cachedFramesDb,
            nyquistHz: result.nyquistHz,
            effectiveCutoffHz: result.effectiveCutoffHz,
            verdict: result.verdict,
            options: options
        )
        return SpectralAnalysisResult(
            verdict: result.verdict,
            confidence: result.confidence,
            effectiveCutoffHz: result.effectiveCutoffHz,
            nyquistHz: result.nyquistHz,
            sampleRateHz: result.sampleRateHz,
            bitDepth: result.bitDepth,
            format: result.format,
            ultrasonicEnergyDb: result.ultrasonicEnergyDb,
            cutoffCliffDropDb: result.cutoffCliffDropDb,
            framesAnalyzed: result.framesAnalyzed,
            summarySentence: result.summarySentence,
            spectrogramImage: image,
            cachedFramesDb: result.cachedFramesDb,
            renderedOptions: options,
            columnTimeRanges: result.columnTimeRanges
        )
    }

    /// Finds treble that drops out and comes back, as MP3 and AAC leave it when they run short of bits. Only parts of the
    /// treble that carry sound at other times count: the silence above a wall is no hole.
    private static func detectSpectralHoles(
        activeFramesDb: [[Float]],
        binHz: Double,
        nyquist: Double,
        refDb: Double
    ) -> Bool {
        guard nyquist >= 21_500.0, activeFramesDb.count >= 16 else { return false }
        let loMid = max(1, Int(10_000.0 / binHz))
        let hiMid = max(loMid + 1, Int(15_000.0 / binHz))
        let loHigh = max(hiMid + 1, Int(16_200.0 / binHz))
        let hiHigh = min(activeFramesDb[0].count - 1, Int(20_500.0 / binHz))
        guard hiHigh > loHigh + 16 else { return false }

        let subBands = 8
        let bandSpan = max(1, (hiHigh - loHigh) / subBands)
        var energeticFrames: [[Double]] = []

        for frame in activeFramesDb {
            var midSum: Float = 0
            for k in loMid..<hiMid { midSum += frame[k] }
            let midMean = Double(midSum) / Double(hiMid - loMid)
            guard midMean > max(-75.0, refDb - 40.0) else { continue }

            var subEnergies: [Double] = []
            for sb in 0..<subBands {
                let s = loHigh + sb * bandSpan
                let e = min(hiHigh, s + bandSpan)
                var sum: Float = 0
                for k in s..<e { sum += frame[k] }
                subEnergies.append(Double(sum) / Double(max(1, e - s)))
            }
            energeticFrames.append(subEnergies)
        }
        guard energeticFrames.count >= 12 else { return false }

        let usedBands = (0..<subBands).filter { band in
            energeticFrames.map { $0[band] }.sorted()[energeticFrames.count * 3 / 4] > -85.0
        }
        let holeFrames = energeticFrames.filter { frame in
            let loudest = frame.max() ?? -120.0
            return loudest > -75.0 && usedBands.filter { frame[$0] < -105.0 && loudest - frame[$0] > 35.0 }.count >= 2
        }
        return Double(holeFrames.count) / Double(energeticFrames.count) >= 0.2
    }

    private static func buildSummarySentence(
        verdict: SpectralVerdict,
        confidence: Double,
        effectiveCutoffHz: Double,
        nyquistHz: Double,
        sampleRateHz: Double,
        format: AudioFormat,
        hasWall: Bool,
        hasUnexplainedWall: Bool
    ) -> String {
        let srStr = sampleRateHz.truncatingRemainder(dividingBy: 1000.0) == 0
            ? "\(Int(sampleRateHz / 1000.0)) kHz"
            : String(format: "%.1f kHz", sampleRateHz / 1000.0)
        let cutStr = String(format: "%.1f kHz", effectiveCutoffHz / 1000.0)
        let nyqStr = String(format: "%.2f kHz", nyquistHz / 1000.0)
        let confWord = confidence >= 0.85
            ? String(localized: "high confidence")
            : (confidence >= 0.65 ? String(localized: "moderate confidence") : String(localized: "low confidence"))

        switch verdict {
        case .verifiedHiRes:
            return String(localized: "Hi-res \(srStr) audio with real content up to \(cutStr), above what a CD can hold.")
        case .verifiedLossless:
            guard effectiveCutoffHz >= nyquistHz * 0.93 else {
                return String(localized: "No sign of lossy encoding found. The music fades out gradually around \(cutStr).")
            }
            return String(localized: "No sign of lossy encoding found. The sound reaches \(cutStr), close to the \(nyqStr) limit of \(srStr) audio. A high-bitrate MP3 or AAC source can look the same.")
        case .upsampled44to48:
            if effectiveCutoffHz > 0 {
                return String(localized: "Suspected 44.1 kHz to 48 kHz upsample (\(confWord)). The sound stops sharply at \(cutStr). CD audio ends at 22.05 kHz, but a 48 kHz file can reach 24 kHz.")
            }
            return String(localized: "Suspected 44.1 kHz to 48 kHz upsample (\(confWord)). The sound stops sharply at 22.05 kHz, where CD audio ends, but a 48 kHz file can reach 24 kHz.")
        case .fakeHiRes:
            if effectiveCutoffHz <= 0 {
                return String(localized: "Suspected fake hi-res \(srStr) audio (\(confWord)). No sustained ultrasonic content detected above 22.5 kHz.")
            }
            return String(localized: "Suspected fake hi-res \(srStr) audio (\(confWord)). The sound stops sharply at \(cutStr), as it does when a CD-quality file is converted to a higher rate.")
        case .fakeLossless:
            guard hasWall else {
                return String(localized: "Suspected fake lossless (\(confWord)). Parts of the treble drop in and out, which is typical of an MP3 or AAC source.")
            }
            return String(localized: "Suspected fake lossless (\(confWord)). The sound stops sharply at \(cutStr), which is typical of an MP3 or AAC source. Some older recordings are limited in the same way.")
        case .lossy:
            return String(localized: "Lossy \(format.displayName) audio with effective frequency cutoff at \(cutStr).")
        case .inconclusive:
            if effectiveCutoffHz <= 0 {
                return String(localized: "Not enough high-frequency content to judge this file. Try a louder passage or another track.")
            }
            if hasUnexplainedWall {
                return String(localized: "Can't tell. The sound stops sharply at \(cutStr). Files made from an MP3 or AAC do that, but so do honest recordings from radio or older digital equipment.")
            }
            if sampleRateHz > 48_000 {
                return String(localized: "Can't tell. There is no music above \(cutStr), but it fades gradually instead of stopping sharply, as quiet or acoustic hi-res recordings do.")
            }
            return String(localized: "Can't tell from this file's sound. The music reaches \(cutStr).")
        case .unscanned:
            return String(localized: "Spectral integrity has not been scanned yet.")
        }
    }

    // MARK: - CoreGraphics Spectrogram Renderer (Magma/Amber-on-Obsidian + Axis Ticks + Reference Lines)

    private static func renderSpectrogramImage(
        framesDb: [[Float]],
        nyquistHz: Double,
        effectiveCutoffHz: Double,
        verdict: SpectralVerdict,
        options: SpectrogramRenderOptions
    ) -> CGImage? {
        let width = options.width
        let height = options.height
        let leftMargin = 62
        let rightMargin = 84
        let topMargin = 22
        let bottomMargin = 24
        let plotW = max(32, width - leftMargin - rightMargin)
        let plotH = max(32, height - topMargin - bottomMargin)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Fill obsidian / paper backdrop (native CG bottom-left origin)
        let isObsidian = options.palette == .magmaObsidian
        if isObsidian {
            ctx.setFillColor(srgb(0x0E / 255.0, 0x0E / 255.0, 0x10 / 255.0))
        } else {
            ctx.setFillColor(srgb(0xF3 / 255.0, 0xF1 / 255.0, 0xEC / 255.0))
        }
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Build raw RGBA bitmap for the spectrogram plot area
        if !framesDb.isEmpty, let binCount = framesDb.first?.count, binCount > 1 {
            var pixels = [UInt8](repeating: 0, count: plotW * plotH * 4)
            let dbSpan = max(1.0, options.maxDb - options.minDb)
            let frameCount = framesDb.count
            let minLogHz = 40.0
            let logDenom = log(max(minLogHz * 2.0, nyquistHz) / minLogHz)

            for py in 0..<plotH {
                // py = 0 is top of image (highest frequency = nyquistHz), py = plotH-1 is bottom (0 Hz)
                let normY = 1.0 - Double(py) / Double(max(1, plotH - 1))
                let targetHz: Double
                switch options.frequencyScale {
                case .linear:
                    targetHz = normY * nyquistHz
                case .logarithmic:
                    targetHz = minLogHz * exp(normY * logDenom)
                }
                let binF = max(0.0, min(Double(binCount - 1), (targetHz / max(1.0, nyquistHz)) * Double(binCount - 1)))
                let b0 = Int(binF)
                let b1 = min(binCount - 1, b0 + 1)
                let bFrac = Float(binF - Double(b0))

                for px in 0..<plotW {
                    let frameF = Double(px) / Double(max(1, plotW - 1)) * Double(max(0, frameCount - 1))
                    let f0 = Int(frameF)
                    let f1 = min(frameCount - 1, f0 + 1)
                    let fFrac = Float(frameF - Double(f0))

                    let v00 = framesDb[f0][b0]
                    let v01 = framesDb[f0][b1]
                    let v10 = framesDb[f1][b0]
                    let v11 = framesDb[f1][b1]
                    let v0 = v00 + (v01 - v00) * bFrac
                    let v1 = v10 + (v11 - v10) * bFrac
                    let db = v0 + (v1 - v0) * fFrac

                    let t = max(0.0, min(1.0, (db - options.minDb) / dbSpan))
                    let (r, g, b) = samplePalette(t: t, palette: options.palette)
                    let idx = (py * plotW + px) * 4
                    pixels[idx] = r
                    pixels[idx + 1] = g
                    pixels[idx + 2] = b
                    pixels[idx + 3] = 255
                }
            }

            if let provider = CGDataProvider(data: Data(pixels) as CFData),
               let plotImage = CGImage(
                   width: plotW,
                   height: plotH,
                   bitsPerComponent: 8,
                   bitsPerPixel: 32,
                   bytesPerRow: plotW * 4,
                   space: colorSpace,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider,
                   decode: nil,
                   shouldInterpolate: false,
                   intent: .defaultIntent
               ) {
                ctx.draw(plotImage, in: CGRect(x: leftMargin, y: bottomMargin, width: plotW, height: plotH))
            }
        }

        // Plot border hairline
        let axisColor = isObsidian ? srgb(0xE8 / 255.0, 0xE6 / 255.0, 0xE0 / 255.0, 0.35) : srgb(0x1C / 255.0, 0x1C / 255.0, 0x1A / 255.0, 0.35)
        let labelColor = isObsidian ? srgb(0xC9 / 255.0, 0xC6 / 255.0, 0xBE / 255.0, 0.92) : srgb(0x2B / 255.0, 0x2B / 255.0, 0x28 / 255.0, 0.92)
        let plotRect = CGRect(x: leftMargin, y: bottomMargin, width: plotW, height: plotH)

        ctx.setStrokeColor(axisColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(plotRect)

        // Helper mapping frequency -> CG Y coordinate (bottom-left origin)
        func yForFrequency(_ hz: Double) -> CGFloat {
            let clamped = max(0.0, min(nyquistHz, hz))
            let norm: Double
            switch options.frequencyScale {
            case .linear:
                norm = clamped / max(1.0, nyquistHz)
            case .logarithmic:
                let minLogHz = 40.0
                norm = log(max(minLogHz, clamped) / minLogHz) / log(max(minLogHz * 2.0, nyquistHz) / minLogHz)
            }
            return CGFloat(bottomMargin) + CGFloat(norm) * CGFloat(plotH)
        }

        // Frequency axis ticks & labels on left margin
        let ticksHz = frequencyTicks(forNyquist: nyquistHz)
        for tickHz in ticksHz {
            let y = yForFrequency(tickHz)
            ctx.setStrokeColor(axisColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: CGFloat(leftMargin) - 5, y: y))
            ctx.addLine(to: CGPoint(x: CGFloat(leftMargin), y: y))
            ctx.strokePath()

            if options.drawLegendText {
                let label = formatTickHz(tickHz)
                drawMonoText(ctx: ctx, text: label, x: 8, y: y - 4, fontSize: 10, color: labelColor)
            }
        }

        // Reference Overlay 1: Nyquist line (top of plot)
        let nyqY = yForFrequency(nyquistHz)
        drawReferenceLine(
            ctx: ctx,
            y: nyqY,
            plotRect: plotRect,
            color: isObsidian ? srgb(0xED / 255.0, 0xEB / 255.0, 0xE6 / 255.0, 0.65) : srgb(0x1C / 255.0, 0x1C / 255.0, 0x1A / 255.0, 0.65),
            dashed: true,
            lineWidth: 1.0,
            label: options.drawOverlayLabels ? String(localized: "Nyquist (\(formatTickHz(nyquistHz)))") : "",
            labelAbove: false
        )

        // Reference Overlay 2: 22.05 kHz CD ceiling when nyquist > 22.3 kHz (48k, 88.2k, 96k, 192k)
        if nyquistHz > 22_300.0 {
            let cdY = yForFrequency(22_050.0)
            drawReferenceLine(
                ctx: ctx,
                y: cdY,
                plotRect: plotRect,
                color: srgb(0xBA / 255.0, 0x7C / 255.0, 0x0E / 255.0, 0.85),
                dashed: true,
                lineWidth: 1.25,
                label: options.drawOverlayLabels ? String(localized: "22.05k CD ceiling") : "",
                labelAbove: true
            )
        }

        // Reference Overlay 3: 24 kHz ceiling when nyquist > 26 kHz (hi-res)
        if nyquistHz > 26_000.0 {
            let k24Y = yForFrequency(24_000.0)
            drawReferenceLine(
                ctx: ctx,
                y: k24Y,
                plotRect: plotRect,
                color: srgb(0x9E / 255.0, 0x9E / 255.0, 0x9E / 255.0, 0.55),
                dashed: true,
                lineWidth: 1.0,
                label: options.drawOverlayLabels ? "24k (48k ceiling)" : "",
                labelAbove: true
            )
        }

        // Reference Overlay 4: Detected effective cutoff line (solid Braun signal orange / crimson)
        if effectiveCutoffHz > 500.0 {
            let cutY = yForFrequency(effectiveCutoffHz)
            let cutoffColor: CGColor = verdict.isSuspect
                ? srgb(0xE5 / 255.0, 0x3E / 255.0, 0x3E / 255.0, 0.95)
                : srgb(0xE2 / 255.0, 0x56 / 255.0, 0x1D / 255.0, 0.95)
            drawReferenceLine(
                ctx: ctx,
                y: cutY,
                plotRect: plotRect,
                color: cutoffColor,
                dashed: false,
                lineWidth: 2.0,
                label: options.drawOverlayLabels ? String(localized: "Cutoff \(String(format: "%.1f", effectiveCutoffHz / 1000.0))k") : "",
                labelAbove: cutY < plotRect.maxY - 22
            )
        }

        // Right-hand dB scale bar
        let barX = CGFloat(leftMargin + plotW + 10)
        let barW: CGFloat = 10
        for py in 0..<plotH {
            let t = Float(py) / Float(max(1, plotH - 1))
            let (r, g, b) = samplePalette(t: t, palette: options.palette)
            ctx.setFillColor(srgb(CGFloat(r) / 255.0, CGFloat(g) / 255.0, CGFloat(b) / 255.0))
            ctx.fill(CGRect(x: barX, y: CGFloat(bottomMargin + py), width: barW, height: 1.2))
        }
        ctx.setStrokeColor(axisColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(CGRect(x: barX, y: CGFloat(bottomMargin), width: barW, height: CGFloat(plotH)))

        if options.drawLegendText {
            drawMonoText(ctx: ctx, text: "\(Int(options.maxDb))", x: barX + barW + 4, y: CGFloat(bottomMargin + plotH - 10), fontSize: 9, color: labelColor)
            drawMonoText(ctx: ctx, text: "\(Int(options.minDb))", x: barX + barW + 4, y: CGFloat(bottomMargin), fontSize: 9, color: labelColor)
            drawMonoText(ctx: ctx, text: "dB", x: barX + barW + 4, y: CGFloat(bottomMargin + plotH / 2 - 4), fontSize: 9, color: labelColor)
        }

        return ctx.makeImage()
    }

    private static func renderEmptySpectrogram(nyquistHz: Double, options: SpectrogramRenderOptions) -> CGImage? {
        renderSpectrogramImage(framesDb: [], nyquistHz: nyquistHz, effectiveCutoffHz: 0, verdict: .inconclusive, options: options)
    }

    /// Magma/Amber-on-Obsidian and Grayscale-Ink color transfer functions (`t` in `0...1`).
    private static func samplePalette(t: Float, palette: SpectrogramPalette) -> (UInt8, UInt8, UInt8) {
        let clamped = max(0.0, min(1.0, t))
        switch palette {
        case .grayscaleInk:
            // Paper light (#F3F1EC) at low energy -> Deep charcoal ink (#1C1C1A) at high energy
            let r = 243.0 - Double(clamped) * 215.0
            let g = 241.0 - Double(clamped) * 213.0
            let b = 236.0 - Double(clamped) * 210.0
            return (UInt8(max(0, min(255, r))), UInt8(max(0, min(255, g))), UInt8(max(0, min(255, b))))

        case .magmaObsidian:
            // Obsidian (#0E0E10) -> Deep plum/indigo -> Crimson/Burnt orange -> Braun Amber (#E2561D) -> Warm gold/white
            let stops: [(t: Float, r: Float, g: Float, b: Float)] = [
                (0.00, 14, 14, 16),
                (0.20, 38, 18, 56),
                (0.45, 118, 32, 72),
                (0.68, 204, 72, 34),
                (0.86, 245, 162, 46),
                (1.00, 255, 244, 214)
            ]
            for i in 0..<(stops.count - 1) {
                let s0 = stops[i]
                let s1 = stops[i + 1]
                if clamped <= s1.t {
                    let u = (clamped - s0.t) / max(1e-5, s1.t - s0.t)
                    let r = s0.r + (s1.r - s0.r) * u
                    let g = s0.g + (s1.g - s0.g) * u
                    let b = s0.b + (s1.b - s0.b) * u
                    return (UInt8(r), UInt8(g), UInt8(b))
                }
            }
            return (255, 244, 214)
        }
    }

    private static func drawReferenceLine(
        ctx: CGContext,
        y: CGFloat,
        plotRect: CGRect,
        color: CGColor,
        dashed: Bool,
        lineWidth: CGFloat,
        label: String,
        labelAbove: Bool
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        if dashed {
            ctx.setLineDash(phase: 0, lengths: [5, 4])
        }
        ctx.move(to: CGPoint(x: plotRect.minX, y: y))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y))
        ctx.strokePath()
        ctx.restoreGState()

        let textY = labelAbove ? min(plotRect.maxY - 14, y + 4) : max(plotRect.minY + 4, y - 14)
        drawMonoText(ctx: ctx, text: label, x: plotRect.minX + 8, y: textY, fontSize: 10, color: color)
    }

    private static func drawMonoText(ctx: CGContext, text: String, x: CGFloat, y: CGFloat, fontSize: CGFloat, color: CGColor) {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func frequencyTicks(forNyquist nyquist: Double) -> [Double] {
        if nyquist >= 45_000 {
            return [0, 8_000, 16_000, 22_050, 32_000, 40_000, nyquist]
        } else if nyquist >= 23_500 {
            return [0, 4_000, 8_000, 12_000, 16_000, 20_000, 22_050, nyquist]
        } else {
            return [0, 4_000, 8_000, 12_000, 16_000, 20_000, nyquist]
        }
    }

    private static func formatTickHz(_ hz: Double) -> String {
        if hz < 1000 { return "\(Int(clamped: hz.rounded()))" }
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.04 {
            return "\(Int(clamped: khz.rounded()))k"
        }
        return String(format: "%.1fk", khz)
    }

    private static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }

    // MARK: - Channel Mixing Helpers

    private static func extractMonoChannel(interleaved: [Float], channels: Int, mode: SpectrogramChannelMode) -> [Float] {
        let frameCount = interleaved.count / channels
        var mono: [Float] = []
        mono.reserveCapacity(frameCount)
        appendMonoChannel(from: interleaved, frameCount: frameCount, channels: channels, mode: mode, into: &mono)
        return mono
    }

    private static func appendMonoChannel(
        from interleaved: [Float],
        frameCount: Int,
        channels: Int,
        mode: SpectrogramChannelMode,
        into output: inout [Float]
    ) {
        if channels == 1 {
            output.append(contentsOf: interleaved.prefix(frameCount))
            return
        }
        switch mode {
        case .left:
            for i in 0..<frameCount {
                output.append(interleaved[i * channels])
            }
        case .right:
            let chIdx = min(1, channels - 1)
            for i in 0..<frameCount {
                output.append(interleaved[i * channels + chIdx])
            }
        case .mid:
            let invCh = 1.0 / Float(channels)
            for i in 0..<frameCount {
                let base = i * channels
                var sum: Float = 0
                for c in 0..<channels { sum += interleaved[base + c] }
                output.append(sum * invCh)
            }
        }
    }
}
