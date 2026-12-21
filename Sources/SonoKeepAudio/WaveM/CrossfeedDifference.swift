import Foundation
import SonoKeepCore

public struct CrossfeedResponse: Sendable, Equatable {
    public let directReal, directImaginary, crossReal, crossImaginary: Double
    public let delaySamples: Int
    public let delaySeconds: Double
    public var directMagnitude: Double { hypot(directReal, directImaginary) }
    public var crossMagnitude: Double { hypot(crossReal, crossImaginary) }
    public var directDB: Double { 20.0 * log10(max(1e-6, directMagnitude)) }
    public var crossDB: Double { 20.0 * log10(max(1e-6, crossMagnitude)) }
    public var relativePhaseRadians: Double? {
        guard min(directMagnitude, crossMagnitude) > 1e-6 else { return nil }
        return atan2(crossImaginary * directReal - crossReal * directImaginary,
                     crossReal * directReal + crossImaginary * directImaginary)
    }
}

public enum CrossfeedDifference {
    public static func response(preset: CrossfeedPreset, sampleRate: Double, frequencyHz: Double) -> CrossfeedResponse {
        guard preset != .off else {
            return CrossfeedResponse(directReal: 1, directImaginary: 0, crossReal: 0, crossImaginary: 0,
                                     delaySamples: 0, delaySeconds: 0)
        }
        let validRate = sampleRate.isFinite ? sampleRate : 48_000.0
        let validFreq = (frequencyHz.isFinite && frequencyHz >= 0) ? frequencyHz : 0.0
        let fs = max(8000, validRate)
        let p = exp(-2 * Double.pi * preset.cutoffHz / fs)
        let g = pow(10, -preset.feedLevelDb / 20)
        let a = 1 / (1 + g)
        let d = Int(min(255, max(1, (0.00025 * fs).rounded())))
        let w = 2 * Double.pi * validFreq / fs
        let x = 1 - p * cos(w), y = p * sin(w)
        let factor = (1 - p) / (x * x + y * y)
        let re = factor * x, im = -factor * y
        let c = cos(w * Double(d)), s = sin(w * Double(d))
        return CrossfeedResponse(directReal: a * (1 + g * (1 - re)), directImaginary: -a * g * im,
                                 crossReal: a * g * (re * c + im * s), crossImaginary: a * g * (im * c - re * s),
                                 delaySamples: d, delaySeconds: Double(d) / fs)
    }

    public static func impulse(preset: CrossfeedPreset, sampleRate: Double, frameCount: Int = 1024)
        -> (direct: [Float], crossed: [Float]) {
        var l = [Float](repeating: 0, count: max(1, frameCount))
        var r = l
        l[0] = 1
        CrossfeedDSP(preset: preset, sampleRate: sampleRate).processStereo(left: &l, right: &r, frameCount: max(1, frameCount))
        return (l, r)
    }
}
