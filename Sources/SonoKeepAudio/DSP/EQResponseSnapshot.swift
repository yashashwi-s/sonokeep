import Foundation
import os
import SonoKeepCore

// MARK: - K2 Mastering EQ Deck Exact Biquad Magnitude & Phase Evaluator

/// Builds immutable `EQResponseSnapshot` curves whose slot staging, identity placeholders,
/// 192-slot cap, and complex `H(e^{jω})` response match `EqualizerDSP.rebuildAndPublishLocked()` identically.
public enum EQResponseSnapshotBuilder: Sendable {

    /// Evaluates combined magnitude (dB), wrapped phase (degrees), and separate Headphone correction (dB)
    /// from an `EQSettings` configuration at `sampleRate`.
    public static func evaluate(
        settings: EQSettings,
        sampleRate: Double = 48_000.0,
        sampleCount: Int = EQPlotGeometry.macSampleCount,
        headphoneProfile: HeadphoneProfile? = nil,
        revision: UInt64 = 0
    ) -> EQResponseSnapshot {
        let resolvedProfile: HeadphoneProfile? = headphoneProfile
            ?? settings.headphoneProfileID.flatMap { HeadphoneProfile.resolve(id: $0) }
        return evaluateRaw(
            isEnabled: settings.isEnabled,
            preampDb: settings.preampDb,
            graphicGainsDb: settings.graphicGainsDb,
            parametricBands: settings.parametricBands,
            headphoneProfile: resolvedProfile,
            sampleRate: sampleRate,
            sampleCount: sampleCount,
            revision: revision
        )
    }

    /// Evaluates an atomically captured `EqualizerDSP` configuration using its original unclamped staged values.
    public static func evaluate(
        configuration: EqualizerDSP.AtomicConfigurationSnapshot,
        sampleCount: Int = EQPlotGeometry.macSampleCount
    ) -> EQResponseSnapshot {
        evaluateRaw(
            isEnabled: configuration.isEnabled,
            preampDb: configuration.preampDb,
            graphicGainsDb: configuration.graphicGainsDb,
            parametricBands: configuration.parametricBands,
            headphoneProfile: configuration.headphoneProfile,
            sampleRate: configuration.sampleRate,
            sampleCount: sampleCount,
            revision: configuration.version
        )
    }

    private static func evaluateRaw(
        isEnabled: Bool,
        preampDb: Double,
        graphicGainsDb: [Double],
        parametricBands: [EQBand],
        headphoneProfile: HeadphoneProfile?,
        sampleRate: Double,
        sampleCount: Int,
        revision: UInt64
    ) -> EQResponseSnapshot {
        let sr = max(8_000.0, sampleRate.isFinite ? sampleRate : 48_000.0)
        let freqs = EQPlotGeometry.logarithmicFrequencies(count: sampleCount, sampleRate: sr)

        var allSlots: [BiquadCoefficients] = []
        allSlots.reserveCapacity(32)
        var headphoneSlots: [BiquadCoefficients] = []
        var combinedPreampDb = 0.0
        var headphonePreampDb = 0.0
        var hasActiveProcessing = false

        // 1. Fixed 10 graphic slots (indices 0..<10), matching EqualizerDSP.rebuildAndPublishLocked()
        for i in 0..<EqualizerDSP.graphicBandCount {
            let gain = (isEnabled && i < graphicGainsDb.count) ? graphicGainsDb[i] : 0.0
            if isEnabled && abs(gain) > 1e-4 {
                let coeffs = BiquadCoefficients.design(
                    type: .peaking,
                    frequencyHz: EQPreset.graphicFrequenciesHz[i],
                    sampleRate: sr,
                    gainDb: gain,
                    q: EqualizerDSP.graphicBandQ
                )
                allSlots.append(coeffs)
                if !coeffs.isIdentity { hasActiveProcessing = true }
            } else {
                allSlots.append(.identity)
            }
        }

        // 2. Parametric bands (disabled bands still occupy identity slots up to maxActiveBands = 192)
        if isEnabled {
            combinedPreampDb += preampDb
            if abs(preampDb) > 1e-4 { hasActiveProcessing = true }

            for band in parametricBands where allSlots.count < EqualizerDSP.maxActiveBands {
                if band.isEnabled {
                    let coeffs = BiquadCoefficients.design(
                        type: band.filterType,
                        frequencyHz: band.frequencyHz,
                        sampleRate: sr,
                        gainDb: band.gainDb,
                        q: band.q
                    )
                    allSlots.append(coeffs)
                    if !coeffs.isIdentity { hasActiveProcessing = true }
                } else {
                    allSlots.append(.identity)
                }
            }
        }

        // 3. AutoEQ Headphone correction profile (independent of user EQ enable toggle, matching EqualizerDSP)
        if let profile = headphoneProfile {
            combinedPreampDb += profile.preampDb
            headphonePreampDb = profile.preampDb
            if abs(profile.preampDb) > 1e-4 { hasActiveProcessing = true }

            for band in profile.bands where allSlots.count < EqualizerDSP.maxActiveBands {
                if band.isEnabled {
                    let coeffs = BiquadCoefficients.design(
                        type: band.filterType,
                        frequencyHz: band.frequencyHz,
                        sampleRate: sr,
                        gainDb: band.gainDb,
                        q: band.q
                    )
                    allSlots.append(coeffs)
                    headphoneSlots.append(coeffs)
                    if !coeffs.isIdentity { hasActiveProcessing = true }
                } else {
                    allSlots.append(.identity)
                }
            }
        }

        let activeAll = allSlots.filter { !$0.isIdentity }
        let activeHeadphone = headphoneSlots.filter { !$0.isIdentity }
        let effectivePreamp = hasActiveProcessing ? combinedPreampDb : 0.0

        var mags: [Double] = []
        var phases: [Double] = []
        mags.reserveCapacity(freqs.count)
        phases.reserveCapacity(freqs.count)

        var hpCurve: [Double]? = headphoneProfile != nil ? [] : nil
        hpCurve?.reserveCapacity(freqs.count)

        for freq in freqs {
            var magSum = effectivePreamp
            var phaseRadSum = 0.0
            for coeffs in activeAll {
                let r = coeffs.complexResponse(atFrequencyHz: freq, sampleRate: sr)
                magSum += r.magnitudeDb
                phaseRadSum += r.phaseRadians
            }
            mags.append(magSum)
            phases.append(EQPlotGeometry.wrapPhaseDegrees(phaseRadSum * 180.0 / Double.pi))

            if headphoneProfile != nil {
                var hpMag = headphonePreampDb
                for coeffs in activeHeadphone {
                    hpMag += coeffs.magnitudeResponseDb(atFrequencyHz: freq, sampleRate: sr)
                }
                hpCurve?.append(hpMag)
            }
        }

        return EQResponseSnapshot(
            frequenciesHz: freqs,
            magnitudeDb: mags,
            phaseDegrees: phases,
            headphoneCorrectionDb: hpCurve,
            sampleRate: sr,
            revision: revision
        )
    }

    /// Evaluates a single parametric filter's individual magnitude curve (in dB) for selected-band highlighting.
    public static func singleBandCurve(
        band: EQBand,
        frequenciesHz: [Double],
        sampleRate: Double = 48_000.0
    ) -> [Double] {
        guard !frequenciesHz.isEmpty else { return [] }
        guard band.isEnabled else { return Array(repeating: 0.0, count: frequenciesHz.count) }
        let sr = max(8_000.0, sampleRate.isFinite ? sampleRate : 48_000.0)
        let coeffs = BiquadCoefficients.design(
            type: band.filterType,
            frequencyHz: band.frequencyHz,
            sampleRate: sr,
            gainDb: band.gainDb,
            q: band.q
        )
        if coeffs.isIdentity { return Array(repeating: 0.0, count: frequenciesHz.count) }
        return frequenciesHz.map { coeffs.magnitudeResponseDb(atFrequencyHz: $0, sampleRate: sr) }
    }
}

public extension EqualizerDSP {
    /// Atomically captures the DSP's currently staged configuration under one lock and evaluates an exact `EQResponseSnapshot`.
    func makeResponseSnapshot(sampleCount: Int = EQPlotGeometry.macSampleCount, revision: UInt64? = nil) -> EQResponseSnapshot {
        let config = captureAtomicConfiguration()
        let snap = EQResponseSnapshotBuilder.evaluate(configuration: config, sampleCount: sampleCount)
        if let revision, revision != snap.revision {
            return EQResponseSnapshot(
                frequenciesHz: snap.frequenciesHz,
                magnitudeDb: snap.magnitudeDb,
                phaseDegrees: snap.phaseDegrees,
                headphoneCorrectionDb: snap.headphoneCorrectionDb,
                sampleRate: snap.sampleRate,
                revision: revision
            )
        }
        return snap
    }
}
