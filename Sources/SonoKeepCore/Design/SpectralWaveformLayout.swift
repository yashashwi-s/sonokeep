import Foundation

// MARK: - Wave K Industrial Reference Palette (WCAG AA Verified on Instrument Paper)

/// Calibrated archival instrument colors independent of arbitrary album-cover hues.
/// Every ink token meets >= 5.25:1 contrast against its corresponding `instrumentPaper`.
public struct WaveKReferencePalette: Sendable, Hashable {
    public let instrumentPaper: StudioSRGB
    public let primaryInk: StudioSRGB
    public let secondaryInk: StudioSRGB
    public let terracottaLow: StudioSRGB
    public let celadonHigh: StudioSRGB
    public let steelReference: StudioSRGB
    public let oxblood: StudioSRGB
    public let prussian: StudioSRGB

    public static let light = WaveKReferencePalette(
        instrumentPaper: StudioSRGB(hex: "#F5F1E7")!,
        primaryInk: StudioSRGB(hex: "#20211F")!,
        secondaryInk: StudioSRGB(hex: "#585B55")!,
        terracottaLow: StudioSRGB(hex: "#93442A")!,
        celadonHigh: StudioSRGB(hex: "#28635B")!,
        steelReference: StudioSRGB(hex: "#556675")!,
        oxblood: StudioSRGB(hex: "#713341")!,
        prussian: StudioSRGB(hex: "#36556C")!
    )

    public static let dark = WaveKReferencePalette(
        instrumentPaper: StudioSRGB(hex: "#191B1B")!,
        primaryInk: StudioSRGB(hex: "#F5F1E7")!,
        secondaryInk: StudioSRGB(hex: "#B8BCB3")!,
        terracottaLow: StudioSRGB(hex: "#F3A07A")!,
        celadonHigh: StudioSRGB(hex: "#91D0BE")!,
        steelReference: StudioSRGB(hex: "#A3BFD3")!,
        oxblood: StudioSRGB(hex: "#EBA4AF")!,
        prussian: StudioSRGB(hex: "#A6C5E1")!
    )

    public static func resolved(isDark: Bool) -> WaveKReferencePalette {
        isDark ? .dark : .light
    }

    /// The same inks on the page colour of the chosen look. Keeps its own paper where one of them would be hard to read.
    public func on(_ page: StudioSRGB) -> WaveKReferencePalette {
        let inks = [primaryInk, secondaryInk, terracottaLow, celadonHigh, steelReference, oxblood, prussian]
        guard inks.allSatisfy({ $0.contrastRatio(against: page) >= 4.5 }) else { return self }
        return WaveKReferencePalette(
            instrumentPaper: page, primaryInk: primaryInk, secondaryInk: secondaryInk, terracottaLow: terracottaLow,
            celadonHigh: celadonHigh, steelReference: steelReference, oxblood: oxblood, prussian: prussian
        )
    }
}

extension WaveKReferencePalette {
    /// On the page of the chosen theme, and with its accent where a tool page marks what is chosen or playing.
    public func themed(_ theme: ResolvedStudioPalette?) -> WaveKReferencePalette {
        guard let theme else { return self }
        let base = on(theme.surfaces.canvas), accent = theme.accent.foreground
        guard accent.contrastRatio(against: base.instrumentPaper) >= 4.5 else { return base }
        return WaveKReferencePalette(
            instrumentPaper: base.instrumentPaper, primaryInk: base.primaryInk, secondaryInk: base.secondaryInk, terracottaLow: accent,
            celadonHigh: base.celadonHigh, steelReference: base.steelReference, oxblood: base.oxblood, prussian: base.prussian
        )
    }
}

// MARK: - K1 Spectral Waveform Data & Layout Contract

/// Per-bucket mean-square spectral energy across three Linkwitz–Riley 4th-order bands:
/// Low (`< 160 Hz`), Mid (`160 Hz – 2,500 Hz`), and High (`> 2,500 Hz`).
public struct SpectralWaveformBin: Codable, Sendable, Equatable, Hashable {
    public let lowPower: Float
    public let midPower: Float
    public let highPower: Float

    /// Mean-square silence floor (~ -70 dBFS) below which chromatic ink suppresses to neutral.
    public static let silencePowerFloor: Float = 1e-7

    public static let silent = SpectralWaveformBin(lowPower: 0, midPower: 0, highPower: 0)

    public init(lowPower: Float, midPower: Float, highPower: Float) {
        self.lowPower = (lowPower.isFinite && lowPower > 0) ? lowPower : 0
        self.midPower = (midPower.isFinite && midPower > 0) ? midPower : 0
        self.highPower = (highPower.isFinite && highPower > 0) ? highPower : 0
    }

    public var totalPower: Float {
        lowPower + midPower + highPower
    }

    public var isSilent: Bool {
        totalPower < Self.silencePowerFloor
    }

    /// Normalized `(low, mid, high)` proportions summing to `1.0`, or `(0, 1, 0)` below the silence floor.
    public var normalizedWeights: (low: Double, mid: Double, high: Double) {
        let total = Double(lowPower) + Double(midPower) + Double(highPower)
        guard total >= Double(Self.silencePowerFloor), total.isFinite else {
            return (0.0, 1.0, 0.0)
        }
        let l = Double(lowPower) / total
        let m = Double(midPower) / total
        let h = Double(highPower) / total
        return (l, m, h)
    }

    /// Integer percentages guaranteed to sum to `100` (largest-remainder rounding), or `(0, 0, 0)` on silence.
    public var percentages: (low: Int, mid: Int, high: Int) {
        guard !isSilent else { return (0, 0, 0) }
        let w = normalizedWeights
        let raw = [w.low * 100.0, w.mid * 100.0, w.high * 100.0]
        var floors = raw.map { max(0, min(100, Int(clamped: $0.rounded(.down)))) }
        let remainder = 100 - (floors[0] + floors[1] + floors[2])
        if remainder > 0 {
            let order = (0..<3).sorted { a, b in
                let fracA = raw[a] - Double(floors[a])
                let fracB = raw[b] - Double(floors[b])
                if fracA != fracB { return fracA > fracB }
                return a < b
            }
            for i in 0..<min(remainder, 3) {
                floors[order[i]] += 1
            }
        }
        return (floors[0], floors[1], floors[2])
    }
}

/// Resolved spectral column ready for pixel-aligned rendering at any display width.
public struct SpectralWaveformColumn: Sendable, Equatable {
    public let peak: Float
    public let rms: Float
    public let bin: SpectralWaveformBin

    public init(peak: Float, rms: Float, bin: SpectralWaveformBin) {
        self.peak = min(1.0, max(0.0, peak.isFinite ? peak : 0))
        self.rms = min(1.0, max(0.0, rms.isFinite ? rms : 0))
        self.bin = bin
    }
}

/// Deterministic geometry, downsampling, color-mixing, and 4× loupe calculations for K1 Spectral Waveform.
public enum SpectralWaveformLayout: Sendable {
    public static let canonicalAnalysisBuckets: Int = 1_536
    /// 2: RMS uses the scale of the peaks.
    public static let currentSpectralVersion: Int = 2
    public static let lowCrossoverHz: Double = 160.0
    public static let highCrossoverHz: Double = 2_500.0

    /// Downsamples (or maps 1:1) source peaks, RMS, and optional spectral bins to `targetColumns`
    /// using maximum for peak/RMS envelopes and frame-weighted arithmetic averaging for band power.
    public static func columns(
        peaks: [Float],
        rms: [Float] = [],
        spectralBins: [SpectralWaveformBin]? = nil,
        targetColumns: Int
    ) -> [SpectralWaveformColumn] {
        guard !peaks.isEmpty, targetColumns > 0 else { return [] }
        let sourceCount = peaks.count
        let outCount = min(sourceCount, targetColumns)
        let hasSpectral = spectralBins?.count == sourceCount

        var result: [SpectralWaveformColumn] = []
        result.reserveCapacity(outCount)

        for col in 0..<outCount {
            let start = (col * sourceCount) / outCount
            let end = max(start + 1, ((col + 1) * sourceCount) / outCount)
            let span = end - start

            var maxPeak: Float = 0
            var sumSqRMS: Double = 0
            var lowSum: Double = 0
            var midSum: Double = 0
            var highSum: Double = 0

            for idx in start..<min(end, sourceCount) {
                let p = peaks[idx]
                if p > maxPeak { maxPeak = p }
                if idx < rms.count {
                    let r = Double(max(0, rms[idx]))
                    sumSqRMS += r * r
                } else {
                    let r = Double(max(0, p)) * 0.65
                    sumSqRMS += r * r
                }
                if hasSpectral, let bin = spectralBins?[idx] {
                    lowSum += Double(bin.lowPower)
                    midSum += Double(bin.midPower)
                    highSum += Double(bin.highPower)
                }
            }

            let colRMS = Float(sqrt(sumSqRMS / Double(max(1, span))))
            let colBin: SpectralWaveformBin
            if hasSpectral {
                let inv = 1.0 / Double(max(1, span))
                colBin = SpectralWaveformBin(
                    lowPower: Float(lowSum * inv),
                    midPower: Float(midSum * inv),
                    highPower: Float(highSum * inv)
                )
            } else {
                colBin = .silent
            }
            result.append(SpectralWaveformColumn(peak: maxPeak, rms: min(maxPeak, colRMS), bin: colBin))
        }
        return result
    }

    /// Precomputed 256-entry IEC 61966-2-1 sRGB-to-linear LUT avoiding repeated `pow()` calls inside per-bar waveform loops.
    private static let sRGBToLinearByteLUT: [Double] = (0..<256).map { byte in
        let c = Double(byte) / 255.0
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    private static let lightPaperLuminance: Double = fastLuminance(WaveKReferencePalette.light.instrumentPaper)
    private static let darkPaperLuminance: Double = fastLuminance(WaveKReferencePalette.dark.instrumentPaper)

    @inline(__always)
    private static func fastLuminance(_ color: StudioSRGB) -> Double {
        0.2126 * sRGBToLinearByteLUT[Int(color.r)]
            + 0.7152 * sRGBToLinearByteLUT[Int(color.g)]
            + 0.0722 * sRGBToLinearByteLUT[Int(color.b)]
    }

    @inline(__always)
    private static func fastContrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    @inline(__always)
    private static func resolveLowHighColors(
        ref: WaveKReferencePalette,
        archivalPreset: StudioAccentPresetID?
    ) -> (low: StudioSRGB, high: StudioSRGB) {
        if let preset = archivalPreset, preset.isStudioPass {
            switch preset {
            case .oxblood, .terracotta, .rosewood, .plum, .copper:
                return (ref.oxblood, ref.prussian)
            case .prussianInk, .cobalt, .indigoCarbon, .machinedTitanium:
                return (ref.terracottaLow, ref.prussian)
            case .amber, .burnishedBrass, .sage, .pineSlate, .oliveDrab:
                return (ref.terracottaLow, ref.celadonHigh)
            default:
                return (ref.terracottaLow, ref.celadonHigh)
            }
        }
        return (ref.terracottaLow, ref.celadonHigh)
    }

    /// Computes calibrated ink color from measured Low / Mid / High energy weights.
    ///
    /// - Free `.referenceSpectral` uses Terracotta (low), Primary Ink (mid), and Celadon (high).
    /// - Optional Studio Pass archival print ink variants subtly remap the low/high poles using
    ///   resolved premium ink presets while preserving contrast against `background`.
    public static func inkColor(
        for bin: SpectralWaveformBin,
        isDark: Bool,
        presentation: WaveformPresentation,
        archivalPreset: StudioAccentPresetID? = nil,
        background: StudioSRGB? = nil
    ) -> StudioSRGB {
        let ref = WaveKReferencePalette.resolved(isDark: isDark)
        let neutral = ref.primaryInk
        guard presentation == .referenceSpectral, !bin.isSilent else {
            return neutral
        }

        let (lowColor, highColor) = resolveLowHighColors(ref: ref, archivalPreset: archivalPreset)
        let w = bin.normalizedWeights
        let r = (Double(lowColor.r) * w.low + Double(neutral.r) * w.mid + Double(highColor.r) * w.high) / 255.0
        let g = (Double(lowColor.g) * w.low + Double(neutral.g) * w.mid + Double(highColor.g) * w.high) / 255.0
        let b = (Double(lowColor.b) * w.low + Double(neutral.b) * w.mid + Double(highColor.b) * w.high) / 255.0
        var blended = StudioSRGB(red: r, green: g, blue: b)

        let surfaceLum = background.map(fastLuminance) ?? (isDark ? darkPaperLuminance : lightPaperLuminance)
        if fastContrastRatio(fastLuminance(blended), surfaceLum) < 3.0 {
            blended = blended.mixed(with: neutral, amount: 0.45)
        }
        return blended
    }

    /// Batch-resolves spectral bar colors with a single surface luminance calculation and
    /// consecutive-bar color memoization to avoid redundant WCAG contrast checks across dense waveforms.
    public static func inkColors(
        for columns: [SpectralWaveformColumn],
        isDark: Bool,
        presentation: WaveformPresentation,
        archivalPreset: StudioAccentPresetID? = nil,
        background: StudioSRGB? = nil
    ) -> [StudioSRGB] {
        guard !columns.isEmpty else { return [] }
        let ref = WaveKReferencePalette.resolved(isDark: isDark)
        let neutral = ref.primaryInk
        guard presentation == .referenceSpectral else {
            return Array(repeating: neutral, count: columns.count)
        }

        let (lowColor, highColor) = resolveLowHighColors(ref: ref, archivalPreset: archivalPreset)
        let surfaceLum = background.map(fastLuminance) ?? (isDark ? darkPaperLuminance : lightPaperLuminance)
        let lowR = Double(lowColor.r), lowG = Double(lowColor.g), lowB = Double(lowColor.b)
        let midR = Double(neutral.r), midG = Double(neutral.g), midB = Double(neutral.b)
        let highR = Double(highColor.r), highG = Double(highColor.g), highB = Double(highColor.b)

        var colors: [StudioSRGB] = []
        colors.reserveCapacity(columns.count)
        var lastRawKey: UInt32 = UInt32.max
        var lastResolved = neutral

        for column in columns {
            let bin = column.bin
            if bin.isSilent {
                colors.append(neutral)
                continue
            }
            let w = bin.normalizedWeights
            let raw = StudioSRGB(
                red: (lowR * w.low + midR * w.mid + highR * w.high) / 255.0,
                green: (lowG * w.low + midG * w.mid + highG * w.high) / 255.0,
                blue: (lowB * w.low + midB * w.mid + highB * w.high) / 255.0
            )
            let packed = (UInt32(raw.r) << 16) | (UInt32(raw.g) << 8) | UInt32(raw.b)
            if packed == lastRawKey {
                colors.append(lastResolved)
                continue
            }
            let resolved: StudioSRGB
            if fastContrastRatio(fastLuminance(raw), surfaceLum) < 3.0 {
                resolved = raw.mixed(with: neutral, amount: 0.45)
            } else {
                resolved = raw
            }
            lastRawKey = packed
            lastResolved = resolved
            colors.append(resolved)
        }
        return colors
    }

    /// Computes the exact 4× horizontal magnifier slice of measured buckets around `progress` (`0...1`)
    /// without fabricating sample-level detail.
    public static func loupeWindow(
        peaks: [Float],
        rms: [Float] = [],
        spectralBins: [SpectralWaveformBin]? = nil,
        progress: Double,
        zoomFactor: Double = 4.0,
        targetColumns: Int = 72
    ) -> (columns: [SpectralWaveformColumn], centerFraction: Double, centerBin: SpectralWaveformBin) {
        guard !peaks.isEmpty else {
            return ([], 0.5, .silent)
        }
        let clampedProgress = min(1.0, max(0.0, progress.isFinite ? progress : 0))
        let count = peaks.count
        let zoom = max(1.0, zoomFactor)
        let windowSpan = max(8, Int((Double(count) / zoom).rounded()))
        let centerIdx = min(count - 1, max(0, Int((clampedProgress * Double(count - 1)).rounded())))

        let half = windowSpan / 2
        let rawStart = centerIdx - half
        let start = max(0, min(max(0, count - windowSpan), rawStart))
        let end = min(count, start + windowSpan)

        let slicePeaks = Array(peaks[start..<end])
        let sliceRMS: [Float] = rms.count == count ? Array(rms[start..<end]) : []
        let sliceSpectral: [SpectralWaveformBin]? = spectralBins?.count == count ? Array(spectralBins![start..<end]) : nil

        let cols = columns(peaks: slicePeaks, rms: sliceRMS, spectralBins: sliceSpectral, targetColumns: targetColumns)
        let denom = max(1, end - start - 1)
        let centerFrac = min(1.0, max(0.0, Double(centerIdx - start) / Double(denom)))
        let centerBin = (spectralBins?.count == count) ? spectralBins![centerIdx] : .silent
        return (cols, centerFrac, centerBin)
    }

    /// Clamps the scrub loupe's center X position within `[loupeWidth/2 + padding, containerWidth - loupeWidth/2 - padding]`.
    public static func clampedLoupeCenterX(
        anchorX: Double,
        loupeWidth: Double,
        containerWidth: Double,
        edgePadding: Double = 8.0
    ) -> Double {
        let half = loupeWidth * 0.5
        let minX = half + edgePadding
        let maxX = max(minX, containerWidth - half - edgePadding)
        return min(maxX, max(minX, anchorX))
    }
}
