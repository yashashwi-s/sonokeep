import Foundation
import os
import SonoKeepCore

/// Real-time-safe Stereo Channel Matrix, Phase Polarity, Mid/Side Width & Headroom Management DSP.
///
/// Audio-thread guarantees:
/// - Zero allocations, non-blocking `os_unfair_lock_trylock`, immediate bypass short-circuit via atomic flag.
/// - Automatically bypassed on DoP / encoded passthrough streams.
public final class StereoMatrixDSP: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var settings: StereoMatrixSettings = StereoMatrixSettings()
    private var isProtectedBypassed: Bool = false

    // Precomputed linear coefficients refreshed only on config updates
    private var headroomGain: Float = 1.0
    private var leftBalanceGain: Float = 1.0
    private var rightBalanceGain: Float = 1.0
    private var polarityLeft: Float = 1.0
    private var polarityRight: Float = 1.0
    private var stereoWidth: Float = 1.0
    private var monoDownmix: Bool = false
    private var swapChannels: Bool = false

    private let activeFlag = CompatAtomicBool(false)

    public init() {}

    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    public var currentSettings: StereoMatrixSettings {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return settings
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        isProtectedBypassed = bypassed
        activeFlag.store(!bypassed && settings.isEffectivelyActive, ordering: .releasing)
        os_unfair_lock_unlock(&lock)
    }

    public func configure(_ newSettings: StereoMatrixSettings) {
        let clamped = StereoMatrixSettings(
            isEnabled: newSettings.isEnabled,
            balance: newSettings.balance,
            monoDownmix: newSettings.monoDownmix,
            swapChannels: newSettings.swapChannels,
            invertPolarityLeft: newSettings.invertPolarityLeft,
            invertPolarityRight: newSettings.invertPolarityRight,
            stereoWidth: newSettings.stereoWidth,
            headroomDb: newSettings.headroomDb
        )

        let hGain = powf(10.0, Float(clamped.headroomDb) / 20.0)
        // Constant-power stereo balance law (-1 = full left, 0 = unity/unity, +1 = full right)
        let bal = Float(clamped.balance)
        let lGain: Float = bal > 0 ? cosf(bal * Float.pi * 0.5) : 1.0
        let rGain: Float = bal < 0 ? cosf((-bal) * Float.pi * 0.5) : 1.0

        os_unfair_lock_lock(&lock)
        self.settings = clamped
        self.headroomGain = hGain
        self.leftBalanceGain = lGain
        self.rightBalanceGain = rGain
        self.polarityLeft = clamped.invertPolarityLeft ? -1.0 : 1.0
        self.polarityRight = clamped.invertPolarityRight ? -1.0 : 1.0
        self.stereoWidth = Float(clamped.stereoWidth)
        self.monoDownmix = clamped.monoDownmix
        self.swapChannels = clamped.swapChannels
        activeFlag.store(!isProtectedBypassed && clamped.isEffectivelyActive, ordering: .releasing)
        os_unfair_lock_unlock(&lock)
    }

    /// Processes stereo PCM buffers in-place on the audio render thread with zero allocations.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard activeFlag.load(ordering: .acquiring) else { return }
        guard os_unfair_lock_trylock(&lock) else { return }

        let hGain = headroomGain
        let lBal = leftBalanceGain
        let rBal = rightBalanceGain
        let polL = polarityLeft
        let polR = polarityRight
        let width = stereoWidth
        let mono = monoDownmix
        let swap = swapChannels
        os_unfair_lock_unlock(&lock)

        let invSqrt2: Float = 0.70710678

        for i in 0..<frameCount {
            var l = left[i] * hGain
            var r = right[i] * hGain

            if swap {
                let tmp = l
                l = r
                r = tmp
            }

            if mono {
                let m = (l + r) * invSqrt2
                l = m
                r = m
            } else if abs(width - 1.0) > 1e-4 {
                let mid = 0.5 * (l + r)
                let side = 0.5 * (l - r) * width
                l = mid + side
                r = mid - side
            }

            left[i] = l * lBal * polL
            right[i] = r * rBal * polR
        }
    }
}

/// Exports SonoKeep parametric/graphic EQ configurations to standard EqualizerAPO `ParametricEQ.txt` format
/// so audiophiles can share curves across macOS, Windows, Peace EQ, and AutoEQ tools.
public enum EqualizerAPOExporter {
    public static func exportText(
        name: String,
        preampDb: Double,
        graphicGainsDb: [Double] = [],
        parametricBands: [EQBand] = []
    ) -> String {
        var lines: [String] = []
        lines.append("# SonoKeep EqualizerAPO Parametric EQ Export: \(name)")
        lines.append(String(format: "Preamp: %.2f dB", preampDb))

        var filterIndex = 1
        let graphicFreqs: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        for (i, gain) in graphicGainsDb.prefix(graphicFreqs.count).enumerated() where abs(gain) >= 0.05 {
            lines.append(
                String(
                    format: "Filter %d: ON PK Fc %.1f Hz Gain %.2f dB Q 1.41",
                    filterIndex,
                    graphicFreqs[i],
                    gain
                )
            )
            filterIndex += 1
        }

        for band in parametricBands {
            let state = band.isEnabled ? "ON" : "OFF"
            let code: String
            switch band.filterType {
            case .peaking: code = "PK"
            case .lowShelf: code = "LSC"
            case .highShelf: code = "HSC"
            case .lowPass: code = "LP"
            case .highPass: code = "HP"
            }
            switch band.filterType {
            case .lowPass, .highPass:
                lines.append(
                    String(
                        format: "Filter %d: %@ %@ Fc %.1f Hz Q %.2f",
                        filterIndex, state, code, band.frequencyHz, band.q
                    )
                )
            case .peaking, .lowShelf, .highShelf:
                lines.append(
                    String(
                        format: "Filter %d: %@ %@ Fc %.1f Hz Gain %.2f dB Q %.2f",
                        filterIndex, state, code, band.frequencyHz, band.gainDb, band.q
                    )
                )
            }
            filterIndex += 1
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
