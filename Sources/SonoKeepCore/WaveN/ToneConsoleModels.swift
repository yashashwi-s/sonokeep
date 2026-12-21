import Foundation

// MARK: - Musical Tone Console (Human-Language Mastering Macro Controls)

/// Six musical, human-language tone sliders (`-10 ... +10`) that map to transparent mastering biquads.
public struct ToneConsoleSettings: Codable, Sendable, Hashable {
    public static let sliderRange: ClosedRange<Double> = -10.0...10.0
    public static let maxBandGainDb: Double = 6.0

    public var isEnabled: Bool
    /// Sub-bass weight at 55 Hz low-shelf (`-10...10` -> `-6...+6 dB`).
    public var subBass: Double {
        didSet { subBass = Self.clampSlider(subBass) }
    }
    /// Lower-mid body and warmth at 180 Hz peaking Q=0.8 (`-10...10` -> `-6...+6 dB`).
    public var warmth: Double {
        didSet { warmth = Self.clampSlider(warmth) }
    }
    /// Vocal clarity and forwardness at 2400 Hz peaking Q=1.1 (`-10...10` -> `-6...+6 dB`).
    public var vocalPresence: Double {
        didSet { vocalPresence = Self.clampSlider(vocalPresence) }
    }
    /// Sibilance de-essing at 6800 Hz peaking Q=2.8 (`+10` attenuates sibilance `-6 dB`; `-10` adds `+6 dB` bite).
    public var sibilanceDeEss: Double {
        didSet { sibilanceDeEss = Self.clampSlider(sibilanceDeEss) }
    }
    /// Upper treble articulation and sparkle at 9500 Hz peaking Q=1.2 (`-10...10` -> `-6...+6 dB`).
    public var trebleSparkle: Double {
        didSet { trebleSparkle = Self.clampSlider(trebleSparkle) }
    }
    /// Openness and ultra-high sheen at 14500 Hz high-shelf (`-10...10` -> `-6...+6 dB`).
    public var air: Double {
        didSet { air = Self.clampSlider(air) }
    }

    public static let flat = ToneConsoleSettings()

    public init(
        isEnabled: Bool = false,
        subBass: Double = 0.0,
        warmth: Double = 0.0,
        vocalPresence: Double = 0.0,
        sibilanceDeEss: Double = 0.0,
        trebleSparkle: Double = 0.0,
        air: Double = 0.0
    ) {
        self.isEnabled = isEnabled
        self.subBass = Self.clampSlider(subBass)
        self.warmth = Self.clampSlider(warmth)
        self.vocalPresence = Self.clampSlider(vocalPresence)
        self.sibilanceDeEss = Self.clampSlider(sibilanceDeEss)
        self.trebleSparkle = Self.clampSlider(trebleSparkle)
        self.air = Self.clampSlider(air)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case subBass
        case warmth
        case vocalPresence
        case sibilanceDeEss
        case trebleSparkle
        case air
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            subBass: try c.decodeIfPresent(Double.self, forKey: .subBass) ?? 0.0,
            warmth: try c.decodeIfPresent(Double.self, forKey: .warmth) ?? 0.0,
            vocalPresence: try c.decodeIfPresent(Double.self, forKey: .vocalPresence) ?? 0.0,
            sibilanceDeEss: try c.decodeIfPresent(Double.self, forKey: .sibilanceDeEss) ?? 0.0,
            trebleSparkle: try c.decodeIfPresent(Double.self, forKey: .trebleSparkle) ?? 0.0,
            air: try c.decodeIfPresent(Double.self, forKey: .air) ?? 0.0
        )
    }

    /// True only when Tone Console is enabled and at least one macro slider is non-zero.
    public var isEffectivelyActive: Bool {
        guard isEnabled else { return false }
        return abs(subBass) > 1e-6
            || abs(warmth) > 1e-6
            || abs(vocalPresence) > 1e-6
            || abs(sibilanceDeEss) > 1e-6
            || abs(trebleSparkle) > 1e-6
            || abs(air) > 1e-6
    }

    internal static func clampSlider(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(sliderRange.upperBound, max(sliderRange.lowerBound, value))
    }
}

/// Maps `ToneConsoleSettings` to transparent mastering parametric biquad bands and safe peak headroom preamp.
public enum ToneConsoleMapper: Sendable {
    private static let dbPerSliderUnit: Double = ToneConsoleSettings.maxBandGainDb / ToneConsoleSettings.sliderRange.upperBound // 0.6 dB/unit

    /// Builds active parametric `EQBand` stages for every non-zero Tone Console slider.
    /// Returns an empty array when `settings.isEnabled == false` or all sliders are zero.
    public static func parametricBands(for settings: ToneConsoleSettings) -> [EQBand] {
        guard settings.isEnabled else { return [] }

        var bands: [EQBand] = []
        bands.reserveCapacity(6)

        let subGain = ToneConsoleSettings.clampSlider(settings.subBass) * dbPerSliderUnit
        if abs(subGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 55.0,
                gainDb: subGain,
                q: 0.7071,
                filterType: .lowShelf,
                isEnabled: true
            ))
        }

        let warmthGain = ToneConsoleSettings.clampSlider(settings.warmth) * dbPerSliderUnit
        if abs(warmthGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 180.0,
                gainDb: warmthGain,
                q: 0.8,
                filterType: .peaking,
                isEnabled: true
            ))
        }

        let vocalGain = ToneConsoleSettings.clampSlider(settings.vocalPresence) * dbPerSliderUnit
        if abs(vocalGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 2_400.0,
                gainDb: vocalGain,
                q: 1.1,
                filterType: .peaking,
                isEnabled: true
            ))
        }

        // Positive sibilanceDeEss attenuates harsh 6.8 kHz sibilance; negative values add bite.
        let deEssGain = -ToneConsoleSettings.clampSlider(settings.sibilanceDeEss) * dbPerSliderUnit
        if abs(deEssGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 6_800.0,
                gainDb: deEssGain,
                q: 2.8,
                filterType: .peaking,
                isEnabled: true
            ))
        }

        let sparkleGain = ToneConsoleSettings.clampSlider(settings.trebleSparkle) * dbPerSliderUnit
        if abs(sparkleGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 9_500.0,
                gainDb: sparkleGain,
                q: 1.2,
                filterType: .peaking,
                isEnabled: true
            ))
        }

        let airGain = ToneConsoleSettings.clampSlider(settings.air) * dbPerSliderUnit
        if abs(airGain) > 1e-6 {
            bands.append(EQBand(
                frequencyHz: 14_500.0,
                gainDb: airGain,
                q: 0.7071,
                filterType: .highShelf,
                isEnabled: true
            ))
        }

        return bands
    }

    /// Computes conservative negative headroom preamp (in dB, `<= 0.0`) preventing positive peak boost clipping
    /// across overlapping adjacent bands.
    public static func recommendedPreampDb(for settings: ToneConsoleSettings) -> Double {
        let bands = parametricBands(for: settings)
        guard !bands.isEmpty else { return 0.0 }

        let freqs = EQPlotGeometry.logarithmicFrequencies(count: 192, sampleRate: 48_000.0)
        var maxPositivePeakDb = 0.0
        for f in freqs {
            let db = EQPlotGeometry.combinedMagnitudeDB(bands: bands, preampDb: 0.0, at: f, sampleRate: 48_000.0)
            if db > maxPositivePeakDb {
                maxPositivePeakDb = db
            }
        }
        guard maxPositivePeakDb > 0.01 else { return 0.0 }
        return -(ceil(maxPositivePeakDb * 10.0) / 10.0)
    }
}
