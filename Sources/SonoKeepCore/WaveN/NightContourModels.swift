import Foundation

// MARK: - Night Contour (ISO 226:2023 Equal-Loudness Compensation)

/// Psychophysically calibrated low-level listening contour based on ISO 226:2023 equal-loudness-level contours.
///
/// At or above the user's calibrated reference SPL (`attenuationBelowReferenceDb <= 0.25 dB`),
/// both bass and treble compensation return exact `0.0 dB` for transparent bit-clean playback.
public struct NightContourSettings: Codable, Sendable, Hashable {
    /// These two shelves follow the ISO 226:2023 difference between two loudness levels within 1 dB from 20 Hz to
    /// 1 kHz and within 1.5 dB up to 12.5 kHz. A shelf reaches only a part of its gain at the frequency the listener
    /// is shown (80 Hz and 10 kHz), so its gain is that much larger.
    public static let lowShelfFrequencyHz: Double = 104.0
    public static let lowShelfQ: Double = 0.365
    public static let lowShelfGainPerBoost: Double = 1.73
    public static let highShelfFrequencyHz: Double = 10_000.0
    public static let highShelfQ: Double = 1.2
    public static let highShelfGainPerBoost: Double = 2.0
    public static let deadbandAttenuationDb: Double = 0.25

    public var isEnabled: Bool
    public var referenceSPLdB: Double {
        didSet { referenceSPLdB = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0) }
    }
    public var listeningVolumeLinear: Double {
        didSet { listeningVolumeLinear = Self.clamp(listeningVolumeLinear, min: 0.001, max: 1.0, fallback: 1.0) }
    }
    public var targetTrackLUFS: Double {
        didSet { targetTrackLUFS = Self.clamp(targetTrackLUFS, min: -36.0, max: 0.0, fallback: -14.0) }
    }
    public var maxBassBoostDb: Double {
        didSet { maxBassBoostDb = Self.clamp(maxBassBoostDb, min: 0.0, max: 15.0, fallback: 12.0) }
    }
    public var maxTrebleBoostDb: Double {
        didSet { maxTrebleBoostDb = Self.clamp(maxTrebleBoostDb, min: 0.0, max: 9.0, fallback: 6.0) }
    }

    public init(
        isEnabled: Bool = false,
        referenceSPLdB: Double = 78.0,
        listeningVolumeLinear: Double = 1.0,
        targetTrackLUFS: Double = -14.0,
        maxBassBoostDb: Double = 12.0,
        maxTrebleBoostDb: Double = 6.0
    ) {
        self.isEnabled = isEnabled
        self.referenceSPLdB = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0)
        self.listeningVolumeLinear = Self.clamp(listeningVolumeLinear, min: 0.001, max: 1.0, fallback: 1.0)
        self.targetTrackLUFS = Self.clamp(targetTrackLUFS, min: -36.0, max: 0.0, fallback: -14.0)
        self.maxBassBoostDb = Self.clamp(maxBassBoostDb, min: 0.0, max: 15.0, fallback: 12.0)
        self.maxTrebleBoostDb = Self.clamp(maxTrebleBoostDb, min: 0.0, max: 9.0, fallback: 6.0)
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case referenceSPLdB
        case listeningVolumeLinear
        case targetTrackLUFS
        case maxBassBoostDb
        case maxTrebleBoostDb
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            referenceSPLdB: try c.decodeIfPresent(Double.self, forKey: .referenceSPLdB) ?? 78.0,
            listeningVolumeLinear: try c.decodeIfPresent(Double.self, forKey: .listeningVolumeLinear) ?? 1.0,
            targetTrackLUFS: try c.decodeIfPresent(Double.self, forKey: .targetTrackLUFS) ?? -14.0,
            maxBassBoostDb: try c.decodeIfPresent(Double.self, forKey: .maxBassBoostDb) ?? 12.0,
            maxTrebleBoostDb: try c.decodeIfPresent(Double.self, forKey: .maxTrebleBoostDb) ?? 6.0
        )
    }

    /// Attenuation introduced by the linear playback volume control (`>= 0 dB`).
    public var volumeAttenuationDb: Double {
        let clampedVol = Self.clamp(listeningVolumeLinear, min: 0.001, max: 1.0, fallback: 1.0)
        return max(0.0, -20.0 * log10(clampedVol))
    }

    /// Estimated playback SPL in dB, clamped to a quiet room floor of 30 dB SPL.
    public var estimatedSPLdB: Double {
        let refSPL = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0)
        let lufs = Self.clamp(targetTrackLUFS, min: -36.0, max: 0.0, fallback: -14.0)
        return max(30.0, refSPL - volumeAttenuationDb + (lufs - (-14.0)) * 0.5)
    }

    /// How many dB below `referenceSPLdB` the current playback level sits (`>= 0 dB`).
    public var attenuationBelowReferenceDb: Double {
        let refSPL = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0)
        return max(0.0, refSPL - estimatedSPLdB)
    }

    /// ISO 226:2023 loudness compensation at 80 Hz in dB (`0.0` when disabled or within deadband).
    public var computedBassBoostDb: Double {
        guard isEnabled, attenuationBelowReferenceDb > Self.deadbandAttenuationDb else {
            return 0.0
        }
        let refSPL = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0)
        let cap = Self.clamp(maxBassBoostDb, min: 0.0, max: 15.0, fallback: 12.0)
        let rawDelta = Self.iso226CompensationDeltaDb(
            alpha: 0.456,
            lu: -10.4,
            tf: 31.5,
            referencePhon: refSPL,
            currentPhon: estimatedSPLdB
        )
        // On the Mac this runs after the limiter, so the boost has to fit into what the volume control has taken away.
        return min(cap, max(0.0, rawDelta), volumeAttenuationDb / Self.lowShelfGainPerBoost)
    }

    /// ISO 226:2023 loudness compensation at 10 kHz in dB (`0.0` when disabled or within deadband).
    public var computedTrebleBoostDb: Double {
        guard isEnabled, attenuationBelowReferenceDb > Self.deadbandAttenuationDb else {
            return 0.0
        }
        let refSPL = Self.clamp(referenceSPLdB, min: 65.0, max: 90.0, fallback: 78.0)
        let cap = Self.clamp(maxTrebleBoostDb, min: 0.0, max: 9.0, fallback: 6.0)
        let rawDelta = Self.iso226CompensationDeltaDb(
            alpha: 0.323,
            lu: -10.9,
            tf: 13.9,
            referencePhon: refSPL,
            currentPhon: estimatedSPLdB
        )
        // On the Mac this runs after the limiter, so the boost has to fit into what the volume control has taken away.
        return min(cap, max(0.0, rawDelta), volumeAttenuationDb / Self.highShelfGainPerBoost)
    }

    /// True only when Night Contour is enabled and applying measurable bass or treble compensation.
    public var isEffectivelyActive: Bool {
        isEnabled && (computedBassBoostDb > 1e-6 || computedTrebleBoostDb > 1e-6)
    }

    /// Converts the active Night Contour shelves into transparent mastering `EQBand` stages.
    public func parametricBands() -> [EQBand] {
        guard isEffectivelyActive else { return [] }
        var bands: [EQBand] = []
        let bass = computedBassBoostDb
        if bass > 1e-6 {
            bands.append(EQBand(
                frequencyHz: Self.lowShelfFrequencyHz,
                gainDb: bass * Self.lowShelfGainPerBoost,
                q: Self.lowShelfQ,
                filterType: .lowShelf,
                isEnabled: true
            ))
        }
        let treble = computedTrebleBoostDb
        if treble > 1e-6 {
            bands.append(EQBand(
                frequencyHz: Self.highShelfFrequencyHz,
                gainDb: treble * Self.highShelfGainPerBoost,
                q: Self.highShelfQ,
                filterType: .highShelf,
                isEnabled: true
            ))
        }
        return bands
    }

    // MARK: - ISO 226:2023 Equal-Loudness Transfer Math

    /// Computes relative SPL excess `L_p(f, L_N) - L_N` in dB from ISO 226:2023 Table 1 parameters.
    private static func iso226RelativeExcessDb(alpha: Double, lu: Double, tf: Double, phon: Double) -> Double {
        let clampedPhon = max(20.0, min(100.0, phon))
        let thresholdTerm = pow(10.0, alpha * (tf + lu) / 10.0)
        let loudnessTerm = pow(4e-10, 0.3 - alpha) * (pow(10.0, 0.03 * clampedPhon) - pow(10.0, 0.072))
        let lp = (10.0 / alpha) * log10(max(loudnessTerm + thresholdTerm, 1e-12)) - lu
        return lp - clampedPhon
    }

    /// Smooth, monotonic compensation delta anchored at `referencePhon - deadbandAttenuationDb`
    /// so the contour begins continuously from `0.0 dB` at the deadband edge.
    private static func iso226CompensationDeltaDb(
        alpha: Double,
        lu: Double,
        tf: Double,
        referencePhon: Double,
        currentPhon: Double
    ) -> Double {
        let anchorPhon = max(20.0, referencePhon - deadbandAttenuationDb)
        guard currentPhon < anchorPhon else { return 0.0 }
        let atAnchor = iso226RelativeExcessDb(alpha: alpha, lu: lu, tf: tf, phon: anchorPhon)
        let atCurrent = iso226RelativeExcessDb(alpha: alpha, lu: lu, tf: tf, phon: currentPhon)
        return max(0.0, atCurrent - atAnchor)
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(hi, Swift.max(lo, value))
    }
}

// MARK: - Hearing Safety Dose Tracking (NIOSH & WHO-ITU)

/// Persisted daily hearing exposure summary stored in `hearing_dose_daily`.
public struct HearingDoseDailyRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String { dayKey }
    public var dayKey: String
    public var listeningSeconds: Double
    public var estimatedEquivalentSPLdB: Double
    public var nioshDosePercent: Double
    public var whoDosePercent: Double
    public var updatedAt: Date

    public init(
        dayKey: String,
        listeningSeconds: Double = 0.0,
        estimatedEquivalentSPLdB: Double = 0.0,
        nioshDosePercent: Double = 0.0,
        whoDosePercent: Double = 0.0,
        updatedAt: Date = Date()
    ) {
        self.dayKey = dayKey
        self.listeningSeconds = max(0.0, listeningSeconds.isFinite ? listeningSeconds : 0.0)
        self.estimatedEquivalentSPLdB = estimatedEquivalentSPLdB.isFinite ? max(0.0, estimatedEquivalentSPLdB) : 0.0
        self.nioshDosePercent = max(0.0, nioshDosePercent.isFinite ? nioshDosePercent : 0.0)
        self.whoDosePercent = max(0.0, whoDosePercent.isFinite ? whoDosePercent : 0.0)
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case dayKey
        case listeningSeconds
        case estimatedEquivalentSPLdB
        case nioshDosePercent
        case whoDosePercent
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            dayKey: try c.decode(String.self, forKey: .dayKey),
            listeningSeconds: try c.decodeIfPresent(Double.self, forKey: .listeningSeconds) ?? 0.0,
            estimatedEquivalentSPLdB: try c.decodeIfPresent(Double.self, forKey: .estimatedEquivalentSPLdB) ?? 0.0,
            nioshDosePercent: try c.decodeIfPresent(Double.self, forKey: .nioshDosePercent) ?? 0.0,
            whoDosePercent: try c.decodeIfPresent(Double.self, forKey: .whoDosePercent) ?? 0.0,
            updatedAt: try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        )
    }
}

public struct HearingDoseSource: Identifiable, Sendable, Hashable {
    public let name: String
    public let url: URL
    public var id: String { name }
}

/// Exact acoustic energy-equivalent SPL (`L_eq`) and NIOSH / WHO-ITU 3 dB exchange-rate dose calculator.
///
/// - NIOSH REL: 85 dB(A) for 8 hours/day (`28,800 s`), 3 dB exchange rate.
/// - WHO-ITU Safe Listening: 80 dB(A) for 40 hours/week (`5.7142857... hours/day = 20,571.42857... s`), 3 dB exchange rate.
public enum HearingDoseMath: Sendable {
    /// Where the limits come from. Whoever sees the numbers can read it there.
    public static let sources: [HearingDoseSource] = [
        ("NIOSH 98-126", "https://www.cdc.gov/niosh/docs/98-126/"),
        ("WHO-ITU H.870", "https://www.itu.int/ITU-T/recommendations/rec.aspx?rec=14953&lang=en"),
    ].compactMap { name, address in URL(string: address).map { HearingDoseSource(name: name, url: $0) } }

    public static let nioshCriterionSPLdB: Double = 85.0
    public static let nioshReferenceSeconds: Double = 8.0 * 3_600.0
    public static let whoReferenceSPLdB: Double = 80.0
    public static let whoDailyReferenceSeconds: Double = (40.0 / 7.0) * 3_600.0
    public static let exchangeRateDb: Double = 3.0

    /// Formats `date` into a canonical local `YYYY-MM-DD` day key.
    public static func dayKey(for date: Date, calendar: Calendar = .gregorianHere) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// `record` if it is about the day of `now`. After midnight the last one is about yesterday until something is played.
    public static func todaysRecord(
        _ record: HearingDoseDailyRecord?, now: Date = Date(), calendar: Calendar = .gregorianHere
    ) -> HearingDoseDailyRecord? {
        record?.dayKey == dayKey(for: now, calendar: calendar) ? record : nil
    }

    /// NIOSH daily dose percentage contributed by `seconds` at `atSPLdB`.
    public static func nioshDosePercent(seconds: Double, atSPLdB: Double) -> Double {
        guard seconds.isFinite, seconds > 0, atSPLdB.isFinite else { return 0.0 }
        let clampedSPL = max(0.0, min(140.0, atSPLdB))
        let allowableSeconds = nioshReferenceSeconds * pow(2.0, (nioshCriterionSPLdB - clampedSPL) / exchangeRateDb)
        guard allowableSeconds > 0 else { return 0.0 }
        return 100.0 * (seconds / allowableSeconds)
    }

    /// WHO-ITU daily allowance percentage contributed by `seconds` at `atSPLdB`.
    public static func whoDosePercent(seconds: Double, atSPLdB: Double) -> Double {
        guard seconds.isFinite, seconds > 0, atSPLdB.isFinite else { return 0.0 }
        let clampedSPL = max(0.0, min(140.0, atSPLdB))
        let allowableSeconds = whoDailyReferenceSeconds * pow(2.0, (whoReferenceSPLdB - clampedSPL) / exchangeRateDb)
        guard allowableSeconds > 0 else { return 0.0 }
        return 100.0 * (seconds / allowableSeconds)
    }

    /// Accumulates an additional exposure slice onto an optional existing daily record using
    /// exact energy-equivalent SPL (`L_eq`) averaging and additive NIOSH/WHO dose percentages.
    public static func accumulate(
        existing: HearingDoseDailyRecord?,
        addSeconds: Double,
        atSPLdB: Double,
        now: Date = Date()
    ) -> HearingDoseDailyRecord {
        let key = existing?.dayKey ?? dayKey(for: now)
        let safeAdd = (addSeconds.isFinite && addSeconds > 0) ? addSeconds : 0.0
        let safeSPL = atSPLdB.isFinite ? max(0.0, min(140.0, atSPLdB)) : 0.0

        guard safeAdd > 0 else {
            if var prev = existing {
                prev.updatedAt = now
                return prev
            }
            return HearingDoseDailyRecord(
                dayKey: key,
                listeningSeconds: 0.0,
                estimatedEquivalentSPLdB: 0.0,
                nioshDosePercent: 0.0,
                whoDosePercent: 0.0,
                updatedAt: now
            )
        }

        let deltaNIOSH = nioshDosePercent(seconds: safeAdd, atSPLdB: safeSPL)
        let deltaWHO = whoDosePercent(seconds: safeAdd, atSPLdB: safeSPL)

        guard let prev = existing, prev.listeningSeconds > 0 else {
            return HearingDoseDailyRecord(
                dayKey: key,
                listeningSeconds: safeAdd,
                estimatedEquivalentSPLdB: safeSPL,
                nioshDosePercent: deltaNIOSH,
                whoDosePercent: deltaWHO,
                updatedAt: now
            )
        }

        let prevSec = prev.listeningSeconds
        let totalSec = prevSec + safeAdd
        let prevSPL = max(0.0, min(140.0, prev.estimatedEquivalentSPLdB))
        let maxSPL = max(prevSPL, safeSPL)
        let energySum = prevSec * pow(10.0, (prevSPL - maxSPL) / 10.0)
            + safeAdd * pow(10.0, (safeSPL - maxSPL) / 10.0)
        let equivalentSPL = maxSPL + 10.0 * log10(max(energySum / totalSec, 1e-18))

        return HearingDoseDailyRecord(
            dayKey: key,
            listeningSeconds: totalSec,
            estimatedEquivalentSPLdB: equivalentSPL,
            nioshDosePercent: prev.nioshDosePercent + deltaNIOSH,
            whoDosePercent: prev.whoDosePercent + deltaWHO,
            updatedAt: now
        )
    }
}
